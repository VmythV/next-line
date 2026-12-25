import SwiftUI

struct CommitGraph {
    struct Row {
        let column: Int
        let incoming: Bool
        let parents: [Int]
        let passing: [(Int, Int)]
    }
    var rows = [String: Row]()
    var width = 1

    init(_ commits: [GitCommit]) {
        let visible = Set(commits.map(\.oid))
        var lanes = [String]()
        for commit in commits {
            let before = lanes
            let incoming = lanes.firstIndex(of: commit.oid)
            let column = incoming ?? lanes.count
            if let incoming { lanes.remove(at: incoming) }
            for parent in commit.parents.reversed() where visible.contains(parent) && !lanes.contains(parent) {
                lanes.insert(parent, at: column)
            }
            let passing = before.enumerated().compactMap { i, oid in
                lanes.firstIndex(of: oid).map { (i, $0) }
            }
            rows[commit.oid] = Row(column: column, incoming: incoming != nil,
                                   parents: commit.parents.compactMap { lanes.firstIndex(of: $0) }, passing: passing)
            width = max(width, column + 1, lanes.count)
        }
    }
}

struct CommitGraphCell: View {
    let row: CommitGraph.Row
    let width: Int

    var body: some View {
        Canvas { context, size in
            let mid = size.height / 2
            func x(_ lane: Int) -> CGFloat {
                6 + CGFloat(lane) * (size.width - 12) / CGFloat(max(1, width - 1))
            }
            func color(_ lane: Int) -> Color { [.sea, .blue, .orange, .purple][lane % 4] }
            func connect(_ start: CGPoint, _ end: CGPoint, _ lane: Int) {
                var path = Path()
                path.move(to: start)
                let y = (start.y + end.y) / 2
                path.addCurve(to: end, control1: CGPoint(x: start.x, y: y), control2: CGPoint(x: end.x, y: y))
                context.stroke(path, with: .color(color(lane)), lineWidth: 1.6)
            }
            let dot = CGPoint(x: x(row.column), y: mid)
            for (from, to) in row.passing {
                connect(CGPoint(x: x(from), y: 0), CGPoint(x: x(to), y: size.height), from)
            }
            if row.incoming { connect(CGPoint(x: dot.x, y: 0), dot, row.column) }
            for parent in row.parents { connect(dot, CGPoint(x: x(parent), y: size.height), parent) }
            context.fill(Path(ellipseIn: CGRect(x: dot.x - 4, y: mid - 4, width: 8, height: 8)), with: .color(color(row.column)))
        }.frame(width: min(74, CGFloat(width) * 12))
            .accessibilityLabel(row.parents.count > 1 ? "合并提交" : "提交")
    }
}
