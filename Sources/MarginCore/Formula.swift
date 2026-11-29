import Foundation

public enum FormulaError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}
/// Offline LaTeX-to-MathML renderer. Unsupported commands preserve their editable source.
public enum Formula {
    public static func render(_ source: String, display: Bool = true) throws -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("$$"), text.hasSuffix("$$"), text.count >= 4 { text = String(text.dropFirst(2).dropLast(2)) }
        else if text.hasPrefix("$"), text.hasSuffix("$"), text.count >= 2 { text = String(text.dropFirst().dropLast()) }
        else if (text.hasPrefix("\\(") && text.hasSuffix("\\)")) || (text.hasPrefix("\\[") && text.hasSuffix("\\]")) {
            text = String(text.dropFirst(2).dropLast(2))
        }
        guard text.count < 12_000 else { throw FormulaError.invalid("请将长公式拆成几个公式块。") }
        var parser = Parser(text)
        return "<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"\(display ? "block" : "inline")\">\(try parser.sequence())</math>"
    }
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
private struct Parser {
    var input: [Character]; var i = 0; var depth = 0
    init(_ s: String) { input = Array(s) }
    var peek: Character? { i < input.count ? input[i] : nil }
    mutating func space() { while peek?.isWhitespace == true { i += 1 } }
    mutating func consume(_ command: String) -> Bool {
        let token = Array("\\" + command)
        guard i + token.count <= input.count, Array(input[i..<(i + token.count)]) == token,
              i + token.count == input.count || !input[i + token.count].isLetter else { return false }
        i += token.count; return true
    }
    mutating func sequence(end: Character? = nil) throws -> String {
        depth += 1; defer { depth -= 1 }
        guard depth <= 48 else { throw FormulaError.invalid("公式嵌套过深。") }
        var result = "", styles = 0
        func wrapped(_ text: String, styles: Int) -> String { "<mrow>" + text + String(repeating: "</mstyle>", count: styles) + "</mrow>" }
        func setStyle(display: Bool, level: Int) {
            if styles > 0 { result += "</mstyle>" }
            result += "<mstyle displaystyle=\"\(display ? "true" : "false")\" scriptlevel=\"\(level)\">"; styles = 1
        }
        while let c = peek {
            if c == end { i += 1; return wrapped(result, styles: styles) }
            if c.isWhitespace { i += 1; continue }
            if c == "%" { while let next = peek, next != "\n" { i += 1 }; continue }
            if consume("displaystyle") { setStyle(display: true, level: 0); continue }
            if consume("textstyle") { setStyle(display: false, level: 0); continue }
            if consume("scriptstyle") { setStyle(display: false, level: 1); continue }
            if consume("scriptscriptstyle") { setStyle(display: false, level: 2); continue }
            if c == "}" { throw FormulaError.invalid("多余的右花括号。") }
            var base = try atom(); var sub: String?; var sup: String?; var limits: Bool?
            space()
            while peek != nil {
                if peek == "%" { while let next = peek, next != "\n" { i += 1 }; space(); continue }
                if consume("limits") { limits = true; space(); continue }
                if consume("nolimits") { limits = false; space(); continue }
                guard let next = peek, next == "^" || next == "_" else { break }
                i += 1
                if next == "^" {
                    guard sup == nil else { throw FormulaError.invalid("同一表达式出现了重复上标，请用花括号分组。") }
                    sup = try atom()
                } else {
                    guard sub == nil else { throw FormulaError.invalid("同一表达式出现了重复下标，请用花括号分组。") }
                    sub = try atom()
                }
                space()
            }
            let underneath = limits ?? base.hasPrefix("<mo movablelimits=")
            if limits == true { base = base.replacingOccurrences(of: "movablelimits=\"true\"", with: "movablelimits=\"false\"") }
            if let sub, let sup { let tag = underneath ? "munderover" : "msubsup"; base = "<\(tag)>\(base)\(sub)\(sup)</\(tag)>" }
            else if let sub { let tag = underneath ? "munder" : "msub"; base = "<\(tag)>\(base)\(sub)</\(tag)>" }
            else if let sup { let tag = underneath ? "mover" : "msup"; base = "<\(tag)>\(base)\(sup)</\(tag)>" }
            result += base
        }
        guard end == nil else { throw FormulaError.invalid("公式缺少闭合括号。") }
        return wrapped(result, styles: styles)
    }
    mutating func optionalGroup() throws -> String? {
        space()
        guard peek == "[" else { return nil }
        i += 1
        return try sequence(end: "]")
    }
    mutating func raw() throws -> String {
        space(); guard peek == "{" else { throw FormulaError.invalid("命令后需要 {…}。") }; i += 1
        var level = 1; var text = ""
        while let c = peek {
            i += 1
            if c == "\\", let next = peek, !next.isLetter { text.append(c); text.append(next); i += 1; continue }
            if c == "{" { level += 1 }
            if c == "}" { level -= 1; if level == 0 { return text } }
            text.append(c)
        }
        throw FormulaError.invalid("缺少右花括号。")
    }
    mutating func atom() throws -> String {
        space()
        while peek == "%" { while let next = peek, next != "\n" { i += 1 }; space() }
        guard let c = peek else { throw FormulaError.invalid("公式尚未写完。") }; i += 1
        if c == "{" { return try sequence(end: "}") }
        if c == "\\" { return try command() }
        if c == "^" || c == "_" || c == "}" { throw FormulaError.invalid("上标或下标前需要一个表达式。") }
        let tag = c.isNumber ? "mn" : c.isLetter ? "mi" : "mo"
        return "<\(tag)>\(Formula.escape(String(c)))</\(tag)>"
    }
    mutating func command() throws -> String {
        var name = ""
        while let c = peek, c.isLetter { name.append(c); i += 1 }
        if name.isEmpty, let c = peek {
            i += 1
            if let width = [",":"0.1667", ">":"0.2222", ";":"0.2778", ":":"0.2222", " ":"0.3333", "!":"-0.1667"][String(c)] { return "<mspace width=\"\(width)em\"/>" }
            if c == "|" { return "<mo>‖</mo>" }
            if c == "\\" {
                space()
                if peek == "[" {
                    var scan = i + 1
                    while scan < input.count, input[scan] != "]" { scan += 1 }
                    if scan < input.count { i = scan + 1 }
                }
                return "<mspace linebreak=\"newline\"/>"
            }
            return "<mo>\(Formula.escape(String(c)))</mo>"
        }
        if ["frac", "dfrac", "tfrac", "cfrac", "binom", "dbinom", "tbinom"].contains(name) {
            let a = try atom(), b = try atom()
            if ["binom", "dbinom", "tbinom"].contains(name) {
                let core = "<mrow><mo>(</mo><mfrac linethickness=\"0\">\(a)\(b)</mfrac><mo>)</mo></mrow>"
                if name == "dbinom" { return "<mstyle displaystyle=\"true\">\(core)</mstyle>" }
                if name == "tbinom" { return "<mstyle displaystyle=\"false\">\(core)</mstyle>" }
                return core
            }
            let frac = "<mfrac>\(a)\(b)</mfrac>"
            if name == "dfrac" || name == "cfrac" { return "<mstyle displaystyle=\"true\">\(frac)</mstyle>" }
            if name == "tfrac" { return "<mstyle displaystyle=\"false\">\(frac)</mstyle>" }
            return frac
        }
        if name == "sqrt" {
            space()
            if peek == "[" { i += 1; let n = try sequence(end: "]"); return "<mroot>\(try atom())\(n)</mroot>" }
            return "<msqrt>\(try atom())</msqrt>"
        }
        if let textStyle = ["text":"", "textrm":"", "textnormal":"", "textup":"", "textmd":"", "mbox":"", "hbox":"",
                            "textbf":"bold", "textit":"italic", "textsf":"sans-serif", "texttt":"monospace",
                            "operatorname":"op", "operatornamewithlimits":"oplim"][name] {
            let isOp = textStyle == "op" || textStyle == "oplim"
            let limits = (textStyle == "oplim") || (name == "operatorname" && peek == "*")
            if name == "operatorname", peek == "*" { i += 1 }
            let value = try raw()
            var plain = "", escaped = false
            for c in value {
                if escaped { if !"\\{}$%&#_ ".contains(c) { plain.append("\\") }; plain.append(c); escaped = false }
                else if c == "\\" { escaped = true } else { plain.append(c) }
            }
            if escaped { plain.append("\\") }
            // WebKit normalizes MathML token whitespace before CSS white-space
            // applies. NBSP retains TeX's intentional text spacing in the output;
            // the user's stored source is untouched.
            let spaced = plain.replacingOccurrences(of: " ", with: "\u{00A0}")
                .replacingOccurrences(of: "\t", with: String(repeating: "\u{00A0}", count: 4))
            if isOp {
                return "<mo\(limits ? " movablelimits=\"true\"" : "") mathvariant=\"normal\">\(Formula.escape(plain))</mo>"
            }
            let variantAttr = textStyle.isEmpty ? "" : " mathvariant=\"\(textStyle)\""
            return "<mtext\(variantAttr)>\(Formula.escape(spaced))</mtext>"
        }
        if let variant = ["mathrm":"normal", "mathbf":"bold", "symbf":"bold", "mathit":"italic", "mathnormal":"normal",
                          "mathbb":"double-struck", "Bbb":"double-struck", "symbb":"double-struck",
                          "mathcal":"script", "mathscr":"script", "symcal":"script",
                          "mathfrak":"fraktur", "symfrak":"fraktur", "mathsf":"sans-serif", "mathtt":"monospace",
                          "boldsymbol":"bold-italic", "bm":"bold-italic", "mathbfit":"bold-italic"][name] {
            return "<mstyle mathvariant=\"\(variant)\">\(try atom())</mstyle>"
        }
        if name == "textcolor" {
            let color = try raw().trimmingCharacters(in: .whitespacesAndNewlines)
            let safe = color.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") } && !color.isEmpty
            let body = try atom()
            return safe ? "<mstyle mathcolor=\"\(color)\">\(body)</mstyle>" : body
        }
        if name == "color" {
            let color = try raw().trimmingCharacters(in: .whitespacesAndNewlines)
            _ = color
            return "<mrow/>"
        }
        if name == "boxed" {
            return "<mrow style=\"border:1px solid currentColor;padding:0.15em 0.35em\">\(try atom())</mrow>"
        }
        if let notation = ["cancel":"updiagonalstrike", "bcancel":"downdiagonalstrike", "xcancel":"updiagonalstrike downdiagonalstrike", "sout":"horizontalstrike"][name] {
            return "<menclose notation=\"\(notation)\">\(try atom())</menclose>"
        }
        if let mark = ["hat":"^", "widehat":"^", "check":"ˇ", "acute":"´", "grave":"ˋ", "breve":"˘", "mathring":"˚",
                       "bar":"¯", "vec":"→", "dot":"˙", "ddot":"¨", "dddot":"⃛", "ddddot":"⃜",
                       "overline":"¯", "tilde":"~", "widetilde":"~",
                       "overleftarrow":"←", "overrightarrow":"→", "overleftrightarrow":"↔", "overbrace":"⏞"][name] {
            return "<mover accent=\"true\">\(try atom())<mo>\(mark)</mo></mover>"
        }
        if let mark = ["underline":"_", "underbar":"_", "underleftarrow":"←", "underrightarrow":"→", "underleftrightarrow":"↔", "underbrace":"⏟"][name] {
            return "<munder accentunder=\"true\">\(try atom())<mo>\(mark)</mo></munder>"
        }
        if let arrow = ["xrightarrow":"→", "xleftarrow":"←", "xleftrightarrow":"↔", "xRightarrow":"⇒", "xLeftarrow":"⇐", "xLeftrightarrow":"⇔", "xmapsto":"↦"][name] {
            let below = try optionalGroup()
            let above = try atom()
            let base = "<mo stretchy=\"true\">\(arrow)</mo>"
            if let below { return "<munderover>\(base)\(below)\(above)</munderover>" }
            return "<mover>\(base)\(above)</mover>"
        }
        if name == "overset" || name == "underset" || name == "stackrel" {
            let script = try atom(), base = try atom(), tag = name == "underset" ? "munder" : "mover"
            return "<\(tag)>\(base)\(script)</\(tag)>"
        }
        if name == "sideset" {
            let left = try atom(), right = try atom(), op = try atom()
            return "<mrow>\(left)\(op)\(right)</mrow>"
        }
        if name == "substack" { let value = try raw(); return try table(value, alignment: "center") }
        if name == "phantom" || name == "hphantom" || name == "vphantom" {
            return "<mphantom>\(try atom())</mphantom>"
        }
        if name == "hspace" || name == "mspace" {
            let spec = try raw().trimmingCharacters(in: .whitespacesAndNewlines)
            let safe = spec.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") } && !spec.isEmpty
            return "<mspace width=\"\(safe ? spec : "1em")\"/>"
        }
        if name == "vspace" { _ = try raw(); return "<mrow/>" }
        if name == "not" {
            return try negatedAtom()
        }
        if ["left", "right", "middle", "big", "Big", "bigg", "Bigg", "bigl", "bigm", "bigr", "Bigl", "Bigm", "Bigr", "biggl", "biggm", "biggr", "Biggl", "Biggm", "Biggr"].contains(name) {
            space()
            if peek == "." { i += 1; return "<mrow/>" }
            let delimiter = try atom()
            return delimiter.replacingOccurrences(of: "<mo>", with: "<mo fence=\"true\" stretchy=\"true\">")
        }
        if let width = ["quad":"1", "qquad":"2", "enspace":"0.5", "enskip":"0.5", "thinspace":"0.1667", "medspace":"0.2222", "thickspace":"0.2778", "negthinspace":"-0.1667", "negmedspace":"-0.2222", "negthickspace":"-0.2778"][name] {
            return "<mspace width=\"\(width)em\"/>"
        }
        if name == "begin" { return try matrix() }
        if let symbol = Self.symbols[name] {
            if ["ell", "hbar", "hslash", "imath", "jmath", "wp", "Bbbk", "aleph", "beth", "gimel", "daleth"].contains(name) { return "<mi>\(symbol)</mi>" }
            if symbol.unicodeScalars.count == 1, let scalar = symbol.unicodeScalars.first, (0x0370...0x03FF).contains(scalar.value) {
                return "<mi\(name.first?.isUppercase == true ? " mathvariant=\"normal\"" : "")>\(symbol)</mi>"
            }
            let limits = ["sum", "prod", "coprod", "bigcup", "bigcap", "bigoplus", "bigotimes", "bigodot", "biguplus", "bigsqcup", "bigvee", "bigwedge"].contains(name)
            return "<mo\(limits ? " movablelimits=\"true\" largeop=\"true\"" : "")>\(Formula.escape(symbol))</mo>"
        }
        if let text = ["lim":"lim", "max":"max", "min":"min", "sup":"sup", "inf":"inf", "limsup":"lim sup", "liminf":"lim inf", "argmax":"arg max", "argmin":"arg min", "esssup":"ess sup", "essinf":"ess inf", "plim":"plim", "injlim":"inj lim", "projlim":"proj lim"][name] {
            return "<mo movablelimits=\"true\" mathvariant=\"normal\">\(text)</mo>"
        }
        if name == "bmod" { return "<mo mathvariant=\"normal\">mod</mo>" }
        if name == "pmod" { return "<mrow><mspace width=\"0.3333em\"/><mo>(</mo><mo mathvariant=\"normal\">mod</mo><mspace width=\"0.2778em\"/>\(try atom())<mo>)</mo></mrow>" }
        if name == "pod" { return "<mrow><mspace width=\"0.3333em\"/><mo>(</mo>\(try atom())<mo>)</mo></mrow>" }
        if ["sin", "cos", "tan", "cot", "sec", "csc", "sinh", "cosh", "tanh", "coth", "sech", "csch",
            "arcsin", "arccos", "arctan", "arccot", "arcsec", "arccsc", "arcsinh", "arccosh", "arctanh",
            "log", "ln", "lg", "exp", "det", "dim", "tr", "Tr", "rank", "diag", "arg", "ker", "hom", "deg",
            "gcd", "lcm", "Pr", "sgn", "sign", "cov", "Cov", "var", "Var", "corr", "Corr", "supp", "span",
            "im", "coker", "codim", "dom", "ran", "Null", "proj", "grad", "curl", "rot", "erf", "erfc",
            "softmax", "sigmoid", "ReLU"].contains(name) {
            return "<mi mathvariant=\"normal\">\(name)</mi>"
        }
        throw FormulaError.invalid("暂不支持命令 \\\(name)，LaTeX 原文会保留。")
    }
    private mutating func negatedAtom() throws -> String {
        space()
        if peek == "\\" {
            let saved = i
            i += 1
            var target = ""
            while let c = peek, c.isLetter { target.append(c); i += 1 }
            let negated: [String: String] = [
                "in":"∉", "equiv":"≢", "approx":"≉", "sim":"≁", "simeq":"≄", "cong":"≇",
                "subset":"⊄", "subseteq":"⊈", "supset":"⊅", "supseteq":"⊉", "sqsubseteq":"⋢", "sqsupseteq":"⋣",
                "le":"≰", "leq":"≰", "ge":"≱", "geq":"≱", "leqslant":"≰", "geqslant":"≱",
                "prec":"⊀", "succ":"⊁", "preceq":"⋠", "succeq":"⋡",
                "mid":"∤", "parallel":"∦", "exists":"∄", "ni":"∌", "owns":"∌",
                "rightarrow":"↛", "leftarrow":"↚", "leftrightarrow":"↮",
                "Rightarrow":"⇏", "Leftarrow":"⇍", "Leftrightarrow":"⇎", "models":"⊭", "vdash":"⊬"
            ]
            if let symbol = negated[target] { return "<mo>\(symbol)</mo>" }
            i = saved
        } else if let c = peek, let mapped = ["=":"≠", "<":"≮", ">":"≯"][String(c)] {
            i += 1
            return "<mo>\(mapped)</mo>"
        }
        let inner = try atom()
        if inner.hasPrefix("<mo>"), inner.hasSuffix("</mo>") {
            let core = String(inner.dropFirst(4).dropLast(5))
            return "<mo>\(core)\u{0338}</mo>"
        }
        return "<mrow><mo>/</mo>\(inner)</mrow>"
    }
    mutating func matrix() throws -> String {
        let env = try raw()
        let allowed: Set<String> = [
            "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix",
            "cases", "rcases", "dcases", "aligned", "align", "align*", "split", "eqnarray", "eqnarray*",
            "gathered", "gather", "gather*", "multline", "multline*", "equation", "equation*", "array"
        ]
        guard allowed.contains(env) else { throw FormulaError.invalid("暂不支持 \(env) 环境。") }
        let beginToken = Array("\\begin{\(env)}"), endToken = Array("\\end{\(env)}")
        var scan = i, nesting = 1, contentsEnd: Int?
        while scan < input.count {
            if scan + beginToken.count <= input.count, Array(input[scan..<(scan + beginToken.count)]) == beginToken {
                nesting += 1; scan += beginToken.count; continue
            }
            if scan + endToken.count <= input.count, Array(input[scan..<(scan + endToken.count)]) == endToken {
                nesting -= 1
                if nesting == 0 { contentsEnd = scan; break }
                scan += endToken.count; continue
            }
            scan += 1
        }
        guard let endIndex = contentsEnd else { throw FormulaError.invalid("缺少 \\end{\(env)}。") }
        let contents = String(input[i..<endIndex])
        i = endIndex + endToken.count
        var bodyContents = contents
        var alignment = ["aligned", "align", "align*", "split"].contains(env) ? "right left"
            : ["eqnarray", "eqnarray*"].contains(env) ? "right center left"
            : ["cases", "rcases", "dcases", "multline", "multline*"].contains(env) ? "left" : "center"
        if env == "array" {
            var temp = Parser(contents)
            let spec = try temp.raw()
            let cols = spec.compactMap { ch -> String? in
                switch ch {
                case "l": return "left"
                case "c": return "center"
                case "r": return "right"
                default: return nil
                }
            }
            if !cols.isEmpty { alignment = cols.joined(separator: " ") }
            bodyContents = String(temp.input[temp.i...])
        }
        let value = try table(bodyContents, alignment: alignment)
        let fences = ["pmatrix":("(",")"), "bmatrix":("[","]"), "Bmatrix":("{","}"), "vmatrix":("|","|"), "Vmatrix":("‖","‖"), "cases":("{",""), "dcases":("{",""), "rcases":("","}")]
        if let f = fences[env] {
            let core = env == "dcases" ? "<mstyle displaystyle=\"true\">\(value)</mstyle>" : value
            return "<mrow>" + (f.0.isEmpty ? "" : "<mo fence=\"true\" stretchy=\"true\">\(f.0)</mo>") + core + (f.1.isEmpty ? "" : "<mo fence=\"true\" stretchy=\"true\">\(f.1)</mo>") + "</mrow>"
        }
        return env == "smallmatrix" ? "<mstyle scriptlevel=\"1\">\(value)</mstyle>" : value
    }
    mutating func table(_ contents: String, alignment: String) throws -> String {
        let rows = Self.split(contents, separator: "\\\\")
            .map { Self.stripLeadingRowSpacing($0) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var html = ""
        for row in rows {
            var cells = ""
            for cell in Self.split(row, separator: "&") {
                var parser = Parser(cell); parser.depth = depth
                cells += "<mtd>\(try parser.sequence())</mtd>"
            }
            html += "<mtr>\(cells)</mtr>"
        }
        return "<mtable columnalign=\"\(alignment)\">\(html)</mtable>"
    }
    private static func stripLeadingRowSpacing(_ row: String) -> String {
        let trimmed = row.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return row }
        let inner = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
        let units = ["pt", "em", "ex", "px", "mm", "cm", "in"]
        guard units.contains(where: { inner.hasSuffix($0) }),
              inner.dropLast(2).allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) else { return row }
        return String(trimmed[trimmed.index(after: close)...])
    }
    /// Alignment characters inside groups/nested environments or escaped with a slash
    /// are inner content, not outer matrix separators.
    private static func split(_ source: String, separator: String) -> [String] {
        let chars = Array(source), token = Array(separator)
        let beginToken = Array("\\begin{"), endToken = Array("\\end{")
        var parts: [String] = [], current = "", index = 0, braces = 0, envDepth = 0
        while index < chars.count {
            if braces == 0, envDepth == 0, index + token.count <= chars.count, Array(chars[index..<(index + token.count)]) == token {
                parts.append(current); current = ""; index += token.count; continue
            }
            if index + beginToken.count <= chars.count, Array(chars[index..<(index + beginToken.count)]) == beginToken {
                envDepth += 1
            } else if index + endToken.count <= chars.count, Array(chars[index..<(index + endToken.count)]) == endToken {
                envDepth = max(0, envDepth - 1)
            }
            let c = chars[index]; current.append(c); index += 1
            if c == "\\", index < chars.count, !chars[index].isLetter { current.append(chars[index]); index += 1; continue }
            if c == "{" { braces += 1 }; if c == "}" { braces = max(0, braces - 1) }
        }
        parts.append(current); return parts
    }
    static let symbols: [String:String] = [
        "alpha":"α", "beta":"β", "gamma":"γ", "delta":"δ", "epsilon":"ϵ", "varepsilon":"ε", "zeta":"ζ", "eta":"η", "theta":"θ", "vartheta":"ϑ", "iota":"ι", "kappa":"κ", "varkappa":"ϰ", "lambda":"λ", "mu":"μ", "nu":"ν", "xi":"ξ", "pi":"π", "varpi":"ϖ", "rho":"ρ", "varrho":"ϱ", "sigma":"σ", "varsigma":"ς", "tau":"τ", "upsilon":"υ", "phi":"ϕ", "varphi":"φ", "chi":"χ", "psi":"ψ", "omega":"ω", "digamma":"ϝ",
        "Gamma":"Γ", "Delta":"Δ", "Theta":"Θ", "Lambda":"Λ", "Xi":"Ξ", "Pi":"Π", "Sigma":"Σ", "Upsilon":"Υ", "Phi":"Φ", "Psi":"Ψ", "Omega":"Ω",
        "imath":"ı", "jmath":"ȷ", "aleph":"ℵ", "beth":"ℶ", "gimel":"ℷ", "daleth":"ℸ", "wp":"℘", "mho":"℧", "Finv":"Ⅎ", "Game":"⅁", "eth":"ð", "Bbbk":"𝕜",
        "sum":"∑", "prod":"∏", "coprod":"∐", "int":"∫", "intop":"∫", "smallint":"∫", "iint":"∬", "iiint":"∭", "iiiint":"⨌", "oint":"∮", "oiint":"∯", "oiiint":"∰", "idotsint":"∫⋯∫",
        "infty":"∞", "partial":"∂", "nabla":"∇", "cdot":"⋅", "cdotp":"·", "ldotp":".", "colon":":", "times":"×", "div":"÷", "pm":"±", "mp":"∓",
        "le":"≤", "leq":"≤", "leqslant":"⩽", "ge":"≥", "geq":"≥", "geqslant":"⩾", "ne":"≠", "neq":"≠", "nleq":"≰", "ngeq":"≱", "nless":"≮", "ngtr":"≯", "lneq":"⪇", "gneq":"⪈",
        "approx":"≈", "napprox":"≉", "approxeq":"≊", "equiv":"≡", "propto":"∝", "sim":"∼", "nsim":"≁", "simeq":"≃", "backsimeq":"⋍", "cong":"≅", "ncong":"≇", "asymp":"≍", "doteq":"≐", "doteqdot":"≑", "fallingdotseq":"≒", "risingdotseq":"≓", "eqcirc":"≖", "circeq":"≗", "triangleq":"≜", "coloneqq":"≔", "eqqcolon":"≕",
        "to":"→", "gets":"←", "rightarrow":"→", "leftarrow":"←", "leftrightarrow":"↔", "Rightarrow":"⇒", "Leftarrow":"⇐", "Leftrightarrow":"⇔", "implies":"⇒", "impliedby":"⟸", "iff":"⇔",
        "mapsto":"↦", "longmapsto":"⟼", "longrightarrow":"⟶", "longleftarrow":"⟵", "longleftrightarrow":"⟷", "Longrightarrow":"⟹", "Longleftarrow":"⟸", "Longleftrightarrow":"⟺",
        "uparrow":"↑", "downarrow":"↓", "updownarrow":"↕", "Uparrow":"⇑", "Downarrow":"⇓", "Updownarrow":"⇕", "nearrow":"↗", "searrow":"↘", "swarrow":"↙", "nwarrow":"↖",
        "hookrightarrow":"↪", "hookleftarrow":"↩", "leftharpoonup":"↼", "leftharpoondown":"↽", "rightharpoonup":"⇀", "rightharpoondown":"⇁", "rightleftharpoons":"⇌", "leftrightharpoons":"⇋",
        "twoheadrightarrow":"↠", "twoheadleftarrow":"↞", "rightarrowtail":"↣", "leftarrowtail":"↢", "looparrowright":"↬", "looparrowleft":"↫", "curvearrowleft":"↶", "curvearrowright":"↷", "circlearrowleft":"↺", "circlearrowright":"↻", "Lsh":"↰", "Rsh":"↱", "rightsquigarrow":"⇝", "leftrightsquigarrow":"↭", "leadsto":"⇝",
        "nrightarrow":"↛", "nleftarrow":"↚", "nleftrightarrow":"↮", "nRightarrow":"⇏", "nLeftarrow":"⇍", "nLeftrightarrow":"⇎", "dashrightarrow":"⇢", "dashleftarrow":"⇠",
        "rightrightarrows":"⇉", "leftleftarrows":"⇇", "leftrightarrows":"⇆", "rightleftarrows":"⇄", "upuparrows":"⇈", "downdownarrows":"⇊",
        "in":"∈", "notin":"∉", "ni":"∋", "owns":"∋", "notni":"∌", "subset":"⊂", "subseteq":"⊆", "subsetneq":"⊊", "subsetneqq":"⫋", "varsubsetneq":"⊊", "nsubset":"⊄", "nsubseteq":"⊈", "supset":"⊃", "supseteq":"⊇", "supsetneq":"⊋", "supsetneqq":"⫌", "varsupsetneq":"⊋", "nsupset":"⊅", "nsupseteq":"⊉", "sqsubset":"⊏", "sqsubseteq":"⊑", "sqsupset":"⊐", "sqsupseteq":"⊒",
        "cup":"∪", "cap":"∩", "bigcup":"⋃", "bigcap":"⋂", "uplus":"⊎", "sqcup":"⊔", "sqcap":"⊓", "setminus":"∖", "smallsetminus":"∖", "emptyset":"∅", "varnothing":"∅",
        "forall":"∀", "exists":"∃", "nexists":"∄", "neg":"¬", "lnot":"¬", "land":"∧", "lor":"∨", "wedge":"∧", "vee":"∨", "barwedge":"⊼", "veebar":"⊻", "doublebarwedge":"⩞", "models":"⊧", "vdash":"⊢", "dashv":"⊣", "vDash":"⊨", "Vdash":"⊩", "Vvdash":"⊪", "nvdash":"⊬", "nvDash":"⊭", "nVdash":"⊮", "nVDash":"⊯", "therefore":"∴", "because":"∵",
        "dots":"…", "dotsb":"⋯", "dotsc":"…", "dotsi":"⋯", "dotsm":"⋯", "dotso":"…", "hdots":"…", "ldots":"…", "cdots":"⋯", "vdots":"⋮", "ddots":"⋱", "iddots":"⋰",
        "langle":"⟨", "rangle":"⟩", "lbrace":"{", "rbrace":"}", "lceil":"⌈", "rceil":"⌉", "lfloor":"⌊", "rfloor":"⌋", "ulcorner":"⌜", "urcorner":"⌝", "llcorner":"⌞", "lrcorner":"⌟", "llbracket":"⟦", "rrbracket":"⟧", "lAngle":"⟪", "rAngle":"⟫", "lgroup":"⟮", "rgroup":"⟯", "lmoustache":"⎰", "rmoustache":"⎱",
        "vert":"|", "lvert":"|", "rvert":"|", "Vert":"‖", "lVert":"‖", "rVert":"‖", "backslash":"\\",
        "oplus":"⊕", "ominus":"⊖", "otimes":"⊗", "oslash":"⊘", "odot":"⊙", "circ":"∘", "bullet":"∙", "ast":"∗", "star":"⋆", "diamond":"⋄", "wr":"≀", "amalg":"⨿", "ltimes":"⋉", "rtimes":"⋊", "bowtie":"⋈", "Join":"⋈", "divideontimes":"⋇", "dotplus":"∔", "smile":"⌣", "frown":"⌢", "bigcirc":"◯", "bigtriangleup":"△", "bigtriangledown":"▽",
        "bigoplus":"⨁", "bigotimes":"⨂", "bigodot":"⨀", "biguplus":"⨄", "bigsqcup":"⨆", "bigvee":"⋁", "bigwedge":"⋀",
        "top":"⊤", "bot":"⊥", "perp":"⊥", "intercal":"⊺", "dagger":"†", "ddagger":"‡", "dag":"†", "ddag":"‡", "ell":"ℓ", "hbar":"ℏ", "hslash":"ℏ", "Re":"ℜ", "Im":"ℑ",
        "mid":"∣", "shortmid":"∣", "nmid":"∤", "nshortmid":"∤", "parallel":"∥", "shortparallel":"∥", "nparallel":"∦", "nshortparallel":"∦",
        "ll":"≪", "gg":"≫", "lll":"⋘", "ggg":"⋙", "lesssim":"≲", "gtrsim":"≳", "lessapprox":"⪅", "gtrapprox":"⪆", "lessgtr":"≶", "gtrless":"≷", "lesseqgtr":"⋚", "gtreqless":"⋛", "prec":"≺", "succ":"≻", "preceq":"≼", "succeq":"≽", "preccurlyeq":"≼", "succcurlyeq":"≽",
        "prime":"′", "dprime":"″", "trprime":"‴", "backprime":"‵", "triangle":"△", "triangledown":"▽", "triangleleft":"◁", "triangleright":"▷", "square":"□", "blacksquare":"■", "Box":"□", "Diamond":"◇", "lozenge":"◊", "blacklozenge":"♦", "angle":"∠", "measuredangle":"∡", "sphericalangle":"∢", "degree":"°",
        "flat":"♭", "natural":"♮", "sharp":"♯", "clubsuit":"♣", "diamondsuit":"♦", "heartsuit":"♥", "spadesuit":"♠", "surd":"√", "checkmark":"✓", "maltese":"✠", "S":"§", "P":"¶", "copyright":"©", "pounds":"£", "yen":"¥"
    ]
}
