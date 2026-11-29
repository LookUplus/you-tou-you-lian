import Foundation

public enum Planner {
    public static func make(observations:[Observation], people:[Person], config:ScanConfiguration, now:Date=Date()) throws -> Plan {
        let targets=people.filter{$0.container==config.container && $0.isCompany && !$0.organization.isEmpty}
        let byName=Dictionary(grouping:targets,by:{TextRules.name($0.organization)})
        let catalog=config.catalogNames.map{Set($0.map(TextRules.name))}
        var owners=[String:Set<String>]()
        for p in people { for n in p.phones {owners[TextRules.phone(n.value),default:[]].insert(p.id)} }
        let groups=Dictionary(grouping:observations.filter{TextRules.isSender($0.sender)},by:{TextRules.phone($0.sender)})
        let smart = config.useLocalHistory == true
        let evidence = smart ? SignatureMatcher.learnedOwners(groups: groups, owners: owners, now: now) : [:]
        let variants = smart ? Dictionary(grouping: targets, by: { SignatureMatcher.key($0.organization) }) : [:]
        let targetsByID = Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let variantCatalog = config.catalogNames.map { Set($0.map(SignatureMatcher.key)) }
        var decisions=[Decision]()
        for sender in groups.keys.sorted() {
            let rows=groups[sender]!,signatures=Set(rows.compactMap{$0.signature}).sorted()
            var d=Decision(sender:sender,signatures:signatures,messageCount:rows.count,lastDate:rows.map{$0.date}.max()!,status:.add,reason:"")
            if !rows.contains(where:{$0.date>=config.since && $0.date<=now.addingTimeInterval(86400)}) { d.status = .outsidePeriod;d.reason="时间范围内没有收到此号码的短信" }
            else if rows.contains(where:{$0.decodingFailed}) {d.status = .decodingFailed;d.reason="存在无法读取正文的短信，无法排除共用号码"}
            else if rows.contains(where:{$0.signature == nil}) {d.status = .unsigned;d.reason="存在未以有效【签名】开头的短信"}
            else if rows.contains(where:{$0.flagged}) {d.status = .flagged;d.reason="本机曾将此号码的短信标记为垃圾信息，需人工核对"}
            else if smart {
                let matches = signatures.map {
                    SignatureMatcher.resolve($0, exactTargets: byName, variants: variants, targetsByID: targetsByID,
                                             evidence: evidence, catalog: variantCatalog)
                }
                if signatures.count > 1 && (matches.contains { $0.person == nil } || Set(matches.compactMap { $0.person?.id }).count != 1) {
                    d.status = .conflictingSignatures
                    d.reason = "同一号码的签名无法全部归入同一张名片"
                } else if let match = matches.first {
                    d.status = match.status
                    d.reason = match.reason
                    if let person = match.person {
                        d.contactID = person.id
                        d.contactName = person.organization
                        let assigned = owners[sender] ?? []
                        if !assigned.subtracting([person.id]).isEmpty {
                            d.status = .assignedElsewhere
                            d.reason = "号码已在其他名片或账户中，跳过"
                        } else if assigned.contains(person.id) {
                            d.status = .alreadySaved
                            d.reason = "已经保存，不重复添加"
                            let fields = person.phones.filter { TextRules.phone($0.value) == sender }
                            if fields.count == 1, let phone = fields.first, TextRules.isSender(phone.value),
                               NumberLabels.isGenericSMS(phone.label),
                               let label = NumberLabels.smsLabel(signatures: signatures, organization: person.organization),
                               !NumberLabels.isGenericSMS(label) {
                                d.status = .relabel
                                d.reason = "来自本机短信签名"
                                d.before = person
                                d.requiresReview = true
                                d.proposedLabel = label
                                d.existingPhone = phone
                            }
                        } else {
                            d.before = person
                            d.proposedLabel = NumberLabels.smsLabel(signatures: signatures, organization: person.organization)
                            d.requiresReview = signatures.count > 1 || matches.contains { $0.requiresReview }
                            if d.requiresReview == true {
                                d.reason = Array(Set(matches.map(\.reason))).sorted().joined(separator: " · ")
                            }
                        }
                    }
                }
            } else {
                let names=Set(signatures.map(TextRules.name))
                if names.count != 1 {d.status = .conflictingSignatures;d.reason="同一号码对应多个品牌，跳过"}
                else if let n=names.first {
                    if let catalog,!catalog.contains(n) {d.status = .outsideCatalog;d.reason="未命中指定 vCards 模板"}
                    else {
                        let matches=byName[n] ?? []
                        if matches.isEmpty {d.status = .unknownSignature;d.reason="目标账户中没有同名公司联系人；请先导入对应的 vCards 名片"}
                        else if matches.count != 1 {d.status = .ambiguousContact;d.reason="目标账户存在多张同名公司名片，先合并或调整名称"}
                        else {
                            let p=matches[0];d.contactID=p.id;d.contactName=p.organization
                            let assigned=owners[sender] ?? []
                            if !assigned.subtracting([p.id]).isEmpty {d.status = .assignedElsewhere;d.reason="号码已在其他名片或账户中，跳过"}
                            else if assigned.contains(p.id) {d.status = .alreadySaved;d.reason="已经保存，不重复添加"}
                            else {d.before=p;d.reason="签名完全匹配"}
                        }
                    }
                }
            }
            decisions.append(d)
        }
        if let phones = config.catalogPhones, !phones.isEmpty {
            decisions.append(contentsOf: serviceLabelSuggestions(targets: targets, owners: owners, catalog: phones, now: now))
        }
        return Plan(createdAt:now,configuration:config,decisions:decisions,scannedMessages:observations.count)
    }

    private static func serviceLabelSuggestions(targets: [Person], owners: [String: Set<String>],
                                                catalog: [CatalogPhone], now: Date) -> [Decision] {
        let sources = Dictionary(grouping: catalog, by: \.number)
        return targets.flatMap { person in
            let byNumber = Dictionary(grouping: person.phones, by: { TextRules.phone($0.value) })
            return person.phones.compactMap { phone -> Decision? in
                guard let number = NumberLabels.serviceNumber(phone.value),
                      owners[number] == [person.id], byNumber[number]?.count == 1,
                      NumberLabels.isGenericService(phone.label),
                      let reference = sources[number],
                      let label = NumberLabels.catalogLabel(for: person.organization, sources: reference) else { return nil }
                return Decision(sender: number, signatures: [], messageCount: 0, lastDate: now, status: .relabel,
                    contactID: person.id, contactName: person.organization, reason: "来自黄页中同企业、同号码的用途",
                    before: person, requiresReview: true, proposedLabel: label, existingPhone: phone)
            }
        }.sorted { $0.sender < $1.sender }
    }

    public static func validateForApply(_ plan:Plan, refreshed:Plan, people:[Person]) throws -> [Decision] {
        guard plan.version == 1 else { throw Failure("不支持的计划版本，请重新扫描。") }
        let changes = plan.changes
        guard Set(changes.map(\.sender)).count == changes.count else { throw Failure("计划中有重复号码。") }
        var result=[Decision]()
        for item in changes {
            guard item.sender == TextRules.phone(item.sender), let id = item.contactID,
                  let old = item.before, old.id == id, old.container == plan.configuration.container,
                  let current = people.first(where: { $0.id == id }), current.organization == item.contactName, current.isCompany,
                  current.container == old.container else { throw Failure("联系人或计划已变化，请重新扫描：\(item.sender)") }
            guard let fresh = refreshed.decisions.first(where: { $0.sender == item.sender }), fresh.contactID == id else {
                throw Failure("号码归属或标签已变化，请重新扫描：\(item.sender)")
            }
            if item.status == .add && (fresh.status == .alreadySaved || fresh.status == .relabel) { continue }
            guard fresh.status == item.status, fresh.signatures == item.signatures,
                  fresh.requiresReview == item.requiresReview, fresh.proposedLabel == item.proposedLabel,
                  fresh.existingPhone == item.existingPhone,
                  Set(current.phones) == Set(old.phones) else {
                throw Failure("短信、号码或标签已变化，请重新扫描：\(item.sender)（\(fresh.reason)）")
            }
            result.append(fresh)
        }
        return result
    }
}
