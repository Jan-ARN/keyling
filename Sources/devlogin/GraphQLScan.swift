import Foundation

/// Reads a GraphQL document far enough to know what it does: whether any operation is a
/// mutation or subscription, and which top-level mutation fields it calls, with aliases resolved
/// and fragments (named and inline) expanded. Anything it cannot read is refused by the caller.
enum GraphQLScan {
    struct Summary: Equatable {
        var hasSubscription = false
        /// Top-level fields of every mutation operation in the document.
        var mutationFields: Set<String> = []
        /// Operations in the document (queries, mutations, subscriptions, shorthand).
        var operationCount = 0
        /// How many top-level mutation fields the document calls, fragments expanded, so two
        /// aliased calls of one mutation count twice.
        var mutationFieldCount = 0
        /// Top-level fields written directly in a mutation's selection, in order, with their
        /// arguments. Fields reached through a fragment are only in `mutationFields`.
        var directMutationFields: [Field] = []
        /// A mutation's top-level selection uses a fragment spread or inline fragment.
        var mutationUsesFragments = false
    }

    struct Field: Equatable {
        var name: String
        var arguments: [String: Argument]
    }

    enum Argument: Equatable {
        case variable(String)
        case literal
    }

    static func scan(_ source: String) throws -> Summary {
        var parser = Parser(tokens: try Lexer.tokens(source))
        return try parser.document()
    }

    // MARK: Lexer

    enum Token: Equatable {
        case punct(String)
        case name(String)
        case value
    }

    enum Lexer {
        private static let single = Set("!$&()=:@[]{}|")

        static func tokens(_ source: String) throws -> [Token] {
            let s = Array(source.unicodeScalars)
            var out: [Token] = []
            var i = 0
            func at(_ k: Int) -> Character? { k < s.count ? Character(s[k]) : nil }
            while i < s.count {
                let c = Character(s[i])
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," || s[i].value == 0xFEFF { i += 1; continue }
                if c == "#" {
                    while i < s.count, s[i] != "\n", s[i] != "\r" { i += 1 }
                    continue
                }
                if single.contains(c) { out.append(.punct(String(c))); i += 1; continue }
                if c == "." {
                    guard at(i + 1) == ".", at(i + 2) == "." else { throw GraphQLError("lone dot") }
                    out.append(.punct("...")); i += 3; continue
                }
                if c == "_" || (c.isASCII && c.isLetter) {
                    let start = i
                    while let d = at(i), d == "_" || (d.isASCII && (d.isLetter || d.isNumber)) { i += 1 }
                    out.append(.name(String(String.UnicodeScalarView(s[start..<i])))); continue
                }
                if c == "-" || (c.isASCII && c.isNumber) {
                    i += 1
                    while let d = at(i), d.isASCII && (d.isNumber || d == "." || d == "e" || d == "E" || d == "+" || d == "-") { i += 1 }
                    if let d = at(i), d == "_" || d.isLetter { throw GraphQLError("name right after a number") }
                    out.append(.value); continue
                }
                if c == "\"" {
                    if at(i + 1) == "\"", at(i + 2) == "\"" {
                        i += 3
                        while true {
                            guard i < s.count else { throw GraphQLError("unterminated block string") }
                            if at(i) == "\\", at(i + 1) == "\"", at(i + 2) == "\"", at(i + 3) == "\"" { i += 4; continue }
                            if at(i) == "\"", at(i + 1) == "\"", at(i + 2) == "\"" { i += 3; break }
                            i += 1
                        }
                    } else {
                        i += 1
                        while true {
                            guard let d = at(i), d != "\n", d != "\r" else { throw GraphQLError("unterminated string") }
                            i += 1
                            if d == "\\" {
                                guard at(i) != nil else { throw GraphQLError("unterminated string") }
                                i += 1
                            } else if d == "\"" {
                                break
                            }
                        }
                    }
                    out.append(.value); continue
                }
                throw GraphQLError("unexpected character")
            }
            return out
        }
    }

    // MARK: Parser

    private struct Selection {
        var fields: [String] = []
        var arguments: [[String: Argument]] = []
        var spreads: [String] = []
        var inline: [Selection] = []
    }

    private struct Parser {
        var tokens: [Token]
        var i = 0
        var fragments: [String: Selection] = [:]
        var mutations: [Selection] = []
        var summary = Summary()

        init(tokens: [Token]) { self.tokens = tokens }

        var peek: Token? { i < tokens.count ? tokens[i] : nil }

        mutating func next() throws -> Token {
            guard i < tokens.count else { throw GraphQLError("unexpected end") }
            defer { i += 1 }
            return tokens[i]
        }

        mutating func expect(_ p: String) throws {
            guard try next() == .punct(p) else { throw GraphQLError("expected \(p)") }
        }

        mutating func name() throws -> String {
            guard case .name(let n) = try next() else { throw GraphQLError("expected a name") }
            return n
        }

        mutating func document() throws -> Summary {
            guard !tokens.isEmpty else { throw GraphQLError("empty document") }
            while peek != nil {
                switch peek {
                case .punct("{"):
                    summary.operationCount += 1
                    _ = try selectionSet()
                case .name("query"), .name("mutation"), .name("subscription"):
                    summary.operationCount += 1
                    let kind = try name()
                    if case .name = peek { _ = try name() }
                    if peek == .punct("(") { try variableDefinitions() }
                    try directives()
                    let set = try selectionSet()
                    if kind == "mutation" { mutations.append(set) }
                    if kind == "subscription" { summary.hasSubscription = true }
                case .name("fragment"):
                    _ = try name()
                    let fragmentName = try name()
                    guard fragmentName != "on", try name() == "on" else { throw GraphQLError("bad fragment") }
                    _ = try name()
                    try directives()
                    guard fragments[fragmentName] == nil else { throw GraphQLError("duplicate fragment") }
                    fragments[fragmentName] = try selectionSet()
                default:
                    throw GraphQLError("only operations and fragments are allowed")
                }
            }
            for set in mutations {
                var seen: Set<String> = []
                var all: [String] = []
                try collect(set, into: &all, seen: &seen)
                summary.mutationFields.formUnion(all)
                summary.mutationFieldCount += all.count
                for (field, arguments) in zip(set.fields, set.arguments) {
                    summary.directMutationFields.append(Field(name: field, arguments: arguments))
                }
                if !set.spreads.isEmpty || !set.inline.isEmpty { summary.mutationUsesFragments = true }
            }
            return summary
        }

        /// Every top-level field, fragments expanded. A fragment spread twice counts once (GraphQL
        /// merges identical fields), and counting it once more only makes the check stricter.
        func collect(_ set: Selection, into fields: inout [String], seen: inout Set<String>) throws {
            fields += set.fields
            for inline in set.inline { try collect(inline, into: &fields, seen: &seen) }
            for spread in set.spreads {
                guard let fragment = fragments[spread] else { throw GraphQLError("unknown fragment") }
                guard seen.insert(spread).inserted else { continue }
                try collect(fragment, into: &fields, seen: &seen)
            }
        }

        mutating func selectionSet() throws -> Selection {
            try expect("{")
            var set = Selection()
            while peek != .punct("}") {
                if peek == .punct("...") {
                    _ = try next()
                    if case .name(let n) = peek, n != "on" {
                        set.spreads.append(try name())
                        try directives()
                    } else {
                        if peek == .name("on") { _ = try next(); _ = try name() }
                        try directives()
                        set.inline.append(try selectionSet())
                    }
                    continue
                }
                var field = try name()
                if peek == .punct(":") {
                    _ = try next()
                    field = try name()
                }
                set.fields.append(field)
                set.arguments.append(peek == .punct("(") ? try arguments() : [:])
                try directives()
                if peek == .punct("{") { _ = try selectionSet() }
            }
            try expect("}")
            guard !set.fields.isEmpty || !set.spreads.isEmpty || !set.inline.isEmpty else { throw GraphQLError("empty selection") }
            return set
        }

        /// A field's or directive's arguments: which are bare variables, which literals. A
        /// repeated argument name is refused (GitHub would pick one; the check might pick the other).
        @discardableResult
        mutating func arguments() throws -> [String: Argument] {
            try expect("(")
            var out: [String: Argument] = [:]
            while peek != .punct(")") {
                let key = try name()
                try expect(":")
                let isVariable = peek == .punct("$")
                let start = i
                try value()
                let argument: Argument
                if isVariable, i == start + 2, case .name(let variable) = tokens[start + 1] {
                    argument = .variable(variable)
                } else {
                    argument = .literal
                }
                guard out.updateValue(argument, forKey: key) == nil else { throw GraphQLError("duplicate argument") }
            }
            try expect(")")
            return out
        }

        mutating func directives() throws {
            while peek == .punct("@") {
                _ = try next()
                _ = try name()
                if peek == .punct("(") { try arguments() }
            }
        }

        mutating func variableDefinitions() throws {
            try expect("(")
            while peek != .punct(")") {
                try expect("$")
                _ = try name()
                try expect(":")
                try type()
                if peek == .punct("=") { _ = try next(); try value() }
                try directives()
            }
            try expect(")")
        }

        mutating func type() throws {
            if peek == .punct("[") {
                _ = try next()
                try type()
                try expect("]")
            } else {
                _ = try name()
            }
            if peek == .punct("!") { _ = try next() }
        }

        mutating func value() throws {
            switch try next() {
            case .punct("$"): _ = try name()
            case .value, .name: break
            case .punct("["):
                while peek != .punct("]") { try value() }
                try expect("]")
            case .punct("{"):
                while peek != .punct("}") {
                    _ = try name()
                    try expect(":")
                    try value()
                }
                try expect("}")
            default: throw GraphQLError("bad value")
            }
        }
    }
}

struct GraphQLError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}
