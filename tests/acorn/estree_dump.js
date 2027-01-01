// estree_dump.js <acorn.js> <source>: acorn's tree in the S-expression form
// Interpres's tests/ast_dump.adb prints, one top-level statement a line.
const fs = require("fs");
const acorn = require(process.argv[2]);
const text = fs.readFileSync(process.argv[3], "utf8");
let ast;
try {
  ast = acorn.parse(text, { ecmaVersion: "latest", sourceType: process.argv[4] || "script", allowHashBang: true,
                           allowReturnOutsideFunction: true, allowAwaitOutsideFunction: false });
} catch (e) { console.log("ERROR " + e.message); process.exit(1); }
const raw = (n) => text.slice(n.start, n.end);
const opt = (n) => (n == null ? "-" : show(n));
const list = (xs) => xs.map((x) => " " + (x === null ? "hole" : show(x))).join("");
function params(ps) {
  return " (Params" + ps.map((p) => " " + (p.type === "AssignmentPattern" ? `(Default ${show(p.left)} ${show(p.right)})`
    : p.type === "RestElement" ? `(Rest ${show(p.argument)})` : show(p))).join("") + ")";
}
function show(n) {
  switch (n.type) {
    case "Identifier": case "PrivateIdentifier": return raw(n);
    case "Literal": return raw(n);
    case "ThisExpression": return "this";
    case "Program": return "(Program" + list(n.body) + ")";
    case "BlockStatement": return "(Block" + list(n.body) + ")";
    case "StaticBlock": return "(StaticBlock" + list(n.body) + ")";
    case "VariableDeclaration": return `(VarDecl ${n.kind}` + list(n.declarations) + ")";
    case "VariableDeclarator": return `(Declarator ${opt(n.id)} ${opt(n.init)})`;
    case "FunctionDeclaration": case "FunctionExpression":
      return `(Function${n.async ? " async" : ""}${n.generator ? " gen" : ""} ${opt(n.id)}${params(n.params)} ${show(n.body)})`;
    case "ArrowFunctionExpression": return `(Arrow${n.async ? " async" : ""}${params(n.params)} ${show(n.body)})`;
    case "AwaitExpression": return `(Await ${show(n.argument)})`;
    case "YieldExpression": return `(Yield${n.delegate ? " delegate" : ""} ${opt(n.argument)})`;
    case "Super": return "super";
    case "ClassDeclaration": case "ClassExpression":
      return `(Class ${opt(n.id)} ${opt(n.superClass)}` + list(n.body.body) + ")";
    case "MethodDefinition":
      return `(Method ${n.kind}${n.static ? " static" : ""}${n.computed ? " computed" : ""} ${show(n.key)} ${show(n.value)})`;
    case "PropertyDefinition":
      return `(Field${n.static ? " static" : ""}${n.computed ? " computed" : ""} ${show(n.key)} ${opt(n.value)})`;
    case "ReturnStatement": return `(Return ${opt(n.argument)})`;
    case "ThrowStatement": return `(Throw ${opt(n.argument)})`;
    case "ExpressionStatement": return `(Expr ${show(n.expression)})`;
    case "IfStatement": return `(If ${show(n.test)} ${show(n.consequent)} ${opt(n.alternate)})`;
    case "ForStatement": return `(For ${opt(n.init)} ${opt(n.test)} ${opt(n.update)} ${show(n.body)})`;
    case "ForInStatement": return `(ForIn ${show(n.left)} ${show(n.right)} ${show(n.body)})`;
    case "ForOfStatement": return `(ForOf${n.await ? " await" : ""} ${show(n.left)} ${show(n.right)} ${show(n.body)})`;
    case "WhileStatement": return `(While ${show(n.test)} ${show(n.body)})`;
    case "DoWhileStatement": return `(DoWhile ${show(n.test)} ${show(n.body)})`;
    case "BreakStatement": return `(Break ${opt(n.label)})`;
    case "ContinueStatement": return `(Continue ${opt(n.label)})`;
    case "TryStatement":
      return `(Try ${show(n.block)} ${n.handler ? opt(n.handler.param) : "-"} ${n.handler ? show(n.handler.body) : "-"} ${opt(n.finalizer)})`;
    case "WithStatement": return `(With ${show(n.object)} ${show(n.body)})`;
    case "EmptyStatement": return "(Empty)";
    case "DebuggerStatement": return "(Debugger)";
    case "SwitchStatement": return `(Switch ${show(n.discriminant)}` + list(n.cases) + ")";
    case "SwitchCase": return `(Case ${opt(n.test)}` + list(n.consequent) + ")";
    case "LabeledStatement": return `(Label ${show(n.label)} ${show(n.body)})`;
    case "TemplateLiteral": return "(Template" + list(n.expressions) + ")";
    case "TaggedTemplateExpression": return `(Tagged ${show(n.tag)} ${show(n.quasi)})`;
    case "ArrayExpression": case "ArrayPattern": return "(Array" + list(n.elements) + ")";
    case "ObjectExpression": case "ObjectPattern": return "(Object" + list(n.properties) + ")";
    case "Property": {
      const flags = (n.method ? " method" : n.shorthand ? " short" : "") + (n.computed ? " computed" : "");
      if (n.shorthand) return n.value.type === "AssignmentPattern"
        ? `(Prop ${n.kind}${flags} ${show(n.key)} ${show(n.value)})` : `(Prop ${n.kind}${flags} ${show(n.key)})`;
      return `(Prop ${n.kind}${flags} ${show(n.key)} ${show(n.value)})`;
    }
    case "SpreadElement": case "RestElement": return `(Spread ${show(n.argument)})`;
    case "AssignmentPattern": return `(Assign = ${show(n.left)} ${show(n.right)})`;
    case "UnaryExpression": return `(Unary ${n.operator} ${show(n.argument)})`;
    case "UpdateExpression": return `(Update ${n.operator} ${n.prefix ? "prefix" : "postfix"} ${show(n.argument)})`;
    case "BinaryExpression": return `(Binary ${n.operator} ${show(n.left)} ${show(n.right)})`;
    case "LogicalExpression": return `(Logical ${n.operator} ${show(n.left)} ${show(n.right)})`;
    case "AssignmentExpression": return `(Assign ${n.operator} ${show(n.left)} ${show(n.right)})`;
    case "ConditionalExpression": return `(Cond ${show(n.test)} ${show(n.consequent)} ${show(n.alternate)})`;
    case "CallExpression": return `(Call${n.optional ? " optional" : ""} ${show(n.callee)}` + list(n.arguments) + ")";
    case "NewExpression": return `(New ${show(n.callee)}` + list(n.arguments) + ")";
    case "MemberExpression":
      return `(Member ${n.computed ? "computed" : "dot"}${n.optional ? " optional" : ""} ${show(n.object)} ${show(n.property)})`;
    case "ChainExpression": return show(n.expression);
    case "ImportExpression": return `(ImportCall ${show(n.source)} ${opt(n.options)})`;
    case "ImportDeclaration": return "(Import" + list(n.specifiers) + ` ${show(n.source)})`;
    case "ImportDefaultSpecifier": return `(Default ${show(n.local)})`;
    case "ImportNamespaceSpecifier": return `(Namespace ${show(n.local)})`;
    case "ImportSpecifier": return `(Spec ${show(n.imported)} ${show(n.local)})`;
    case "ExportSpecifier": return `(Spec ${show(n.local)} ${show(n.exported)})`;
    case "ExportNamedDeclaration": return `(ExportNamed ${opt(n.declaration)}` + list(n.specifiers) + ` ${opt(n.source)})`;
    case "ExportDefaultDeclaration": return `(ExportDefault ${show(n.declaration)})`;
    case "ExportAllDeclaration": return `(ExportAll ${opt(n.exported)} ${show(n.source)})`;
    case "SequenceExpression": return "(Seq" + list(n.expressions) + ")";
    case "MetaProperty": return `(MetaProperty ${n.meta.name} ${n.property.name})`;
    default: return `(UNSUPPORTED ${n.type})`;
  }
}
console.log("(Program");
for (const s of ast.body) console.log(show(s));
console.log(")");
