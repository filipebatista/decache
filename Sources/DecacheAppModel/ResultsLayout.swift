import Foundation
import DecacheCore

/// How the results list is ordered: what you can clean comes first, what was kept is tucked away.
public enum ResultsLayout {
    /// Sections with something to clean first (largest first), then blocked ones, then the rest.
    /// Ties keep their original order.
    public static func orderedSections(_ sections: [SectionResult]) -> [SectionResult] {
        func rank(_ s: SectionResult) -> Int {
            if s.candidateBytes > 0 || !s.candidates.isEmpty { return 0 }
            if s.items.contains(where: { $0.disposition == .blocked }) { return 1 }
            return 2
        }
        return sections.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            if ra != rb { return ra < rb }
            if ra == 0, a.element.candidateBytes != b.element.candidateBytes {
                return a.element.candidateBytes > b.element.candidateBytes
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Rows shown right away (candidates, blocked, info) and rows folded under "Show N kept".
    public static func split(_ section: SectionResult) -> (visible: [CleanupItem], kept: [CleanupItem]) {
        func rank(_ i: CleanupItem) -> Int {
            switch i.disposition {
            case .remove: return 0
            case .blocked: return 1
            case .info: return 2
            case .keep: return 3
            }
        }
        let sorted = section.items.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            if ra != rb { return ra < rb }
            if a.element.bytes != b.element.bytes { return a.element.bytes > b.element.bytes }
            return a.offset < b.offset
        }.map(\.element)
        return (sorted.filter { $0.disposition != .keep }, sorted.filter { $0.disposition == .keep })
    }
}
