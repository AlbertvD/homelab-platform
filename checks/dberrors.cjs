// C6 database errors may not be ignored: the analyser. Run by checks/dberrors.sh with the pinned node, after the
// repo's frozen --ignore-scripts install, before any repo command. It uses the TypeScript the repo's lockfile
// installed (same trust as C5) and writes JSON; checks/dberrors.py turns that into the result.
//
//   node dberrors.cjs <repo> <out.json> [--handlers=<json list of callee names>] <tsconfig>...
//
// A SITE is a database result judged by type:
//   (a) a call whose signature is declared in node_modules/@supabase/* and whose awaited type has `data` and `error`,
//       counted at the top of the chain (a builder stored in a variable is judged where it is awaited);
//   (b) any `await E`, `E.then(...)` or element of `Promise.all([...])` whose awaited type is declared in
//       @supabase/*, wherever the called function is declared (a repo wrapper that returns a builder);
//   (c) by name, counted and printed: a call named from or rpc whose type is `any` (a repo-declared client interface
//       that returns any), climbed to the top of its chain by syntax.
// A site is HANDLED when `error` is read in an expression that is not only a console.* argument or an `if` whose
// branch does only that; or throwOnError() is in the chain; or the result or builder is returned; or it is passed
// to a configured handler. Per element for Promise.all. Stored results, destructured aliases and res.error are
// followed. The branch of `if (error)` handles it only if it throws, returns a value that contains the error, calls
// something with the error (or an expression reading it) as an argument, or calls a name in --notifiers (config
// checks.dberrors.notifiers); anything else (empty, console-only, only a return, setLoading(false), toast('x') when
// toast is not a notifier) is not handled. Forms (the last part of an old-case key): bare-await, unawaited,
// destructure-no-error, error-unread, console-only, empty-branch, return-only, no-handling, then-no-error, result-no-error, data-only, passed-unhandled, other.
const path = require('path'), fs = require('fs'), { createRequire } = require('module')

const argv = process.argv.slice(2)
const repo = path.resolve(argv[0]), outFile = argv[1]
let handlers = [], notifiers = [], root = '.'
const cfgs = []
for (const a of argv.slice(2)) { if (a.startsWith('--handlers=')) handlers = JSON.parse(a.slice(11)); else if (a.startsWith('--notifiers=')) notifiers = JSON.parse(a.slice(12)); else if (a.startsWith('--root=')) root = a.slice(7); else cfgs.push(a) }
function fatal(msg) { fs.writeFileSync(outFile, JSON.stringify({ fatal: msg })); process.exit(0) }
let ts
try { ts = createRequire(path.join(repo, root, 'x.js'))('typescript') } catch (e) { fatal('typescript could not be loaded from ' + path.join(repo, root, 'node_modules') + ': ' + e.message) }

const SB = /node_modules\/@supabase\/([a-z-]+)\//
const out = { fatal: null, tsVersion: ts.version, sbPackages: {}, projects: [], files: [], sites: [] }
const seen = new Set()
const WRITE = /^(insert|update|upsert|delete)$/

const isSbFile = f => SB.test(f.replace(/\\/g, '/'))
function declaredInSb(sym) {
  if (!sym || !sym.declarations) return false
  return sym.declarations.some(d => isSbFile(d.getSourceFile().fileName))
}

for (const cfgRel of cfgs) {
  const cfgPath = path.resolve(repo, cfgRel)
  let parsed
  try {
    parsed = ts.getParsedCommandLineOfConfigFile(cfgPath, {}, { ...ts.sys, onUnRecoverableConfigFileDiagnostic: d => { throw new Error(ts.flattenDiagnosticMessageText(d.messageText, '\n')) } })
  } catch (e) { fatal('project ' + cfgRel + ' cannot be read: ' + e.message) }
  if (!parsed) fatal('project ' + cfgRel + ' cannot be read')
  const prog = ts.createProgram({ rootNames: parsed.fileNames, options: { ...parsed.options, noEmit: true, composite: false, incremental: false } })
  const chk = prog.getTypeChecker()
  out.projects.push({ project: cfgRel, files: parsed.fileNames.length })
  for (const sf of prog.getSourceFiles()) {
    const fn = sf.fileName.replace(/\\/g, '/')
    const m = SB.exec(fn)
    if (m && !out.sbPackages[m[1]]) {
      try { out.sbPackages[m[1]] = JSON.parse(fs.readFileSync(fn.slice(0, m.index + m[0].length) + 'package.json', 'utf8')).version } catch { out.sbPackages[m[1]] = '?' }
    }
  }
  for (const sf of prog.getSourceFiles()) {
    const rel = path.relative(repo, sf.fileName).replace(/\\/g, '/')
    if (rel.startsWith('..') || rel.includes('node_modules') || sf.isDeclarationFile) continue
    if (seen.has(rel)) continue
    seen.add(rel); out.files.push(rel)
    analyse(sf, rel, chk)
  }
}

function analyse(sf, rel, chk) {
  const lineOf = n => sf.getLineAndCharacterOfPosition(n.getStart(sf)).line + 1
  // the variable an identifier reads; at a shorthand property ({ error }) the checker gives the property, not the variable
  const symOf = id => (id.parent && ts.isShorthandPropertyAssignment(id.parent) && id.parent.name === id) ? chk.getShorthandAssignmentValueSymbol(id.parent) : chk.getSymbolAtLocation(id)
  const uses = new Map()
  ;(function idx(n) { if (ts.isIdentifier(n)) { const s = symOf(n); if (s) (uses.get(s) || uses.set(s, []).get(s)).push(n) } ts.forEachChild(n, idx) })(sf)
  const refsOf = id => { const s = symOf(id); return (uses.get(s) || []).filter(x => x !== id) }

  const strip = n => {
    let aw = false
    while (n.parent && (ts.isParenthesizedExpression(n.parent) || ts.isAwaitExpression(n.parent) || ts.isNonNullExpression(n.parent) || ts.isAsExpression(n.parent) || ts.isSatisfiesExpression(n.parent))) {
      if (ts.isAwaitExpression(n.parent)) aw = true
      n = n.parent
    }
    return { n, aw }
  }
  const unwrapDown = n => { while (ts.isParenthesizedExpression(n) || ts.isNonNullExpression(n) || ts.isAsExpression(n) || ts.isSatisfiesExpression(n) || ts.isAwaitExpression(n)) n = n.expression; return n }

  // does the awaited type hold data and error
  const respMembers = t => { let aw; try { aw = chk.getAwaitedType(t) } catch { return [] } if (!aw) return []; return aw.isUnion() ? aw.types : [aw] }
  const hasDataError = t => respMembers(t).some(x => x.getProperty('error'))   // owner decision: any awaited supabase result with an error field (auth.signOut() has only error)
  const sbDeclared = t => respMembers(t).some(x => declaredInSb(x.aliasSymbol) || declaredInSb(x.getSymbol()))
  const sigPkg = n => { // (a): package of the signature's declaration
    let sig; try { sig = chk.getResolvedSignature(n) } catch { return null }
    const d = sig && sig.declaration; if (!d) return null
    const mm = SB.exec(d.getSourceFile().fileName.replace(/\\/g, '/')); return mm ? mm[1] : null
  }
  const isResultCall = n => { if (!ts.isCallExpression(n)) return null; const pk = sigPkg(n); if (!pk) return null; return hasDataError(chk.getTypeAtLocation(n)) ? pk : null }

  const isConsoleCall = c => ts.isCallExpression(c) && ts.isPropertyAccessExpression(c.expression) && ts.isIdentifier(c.expression.expression) && c.expression.expression.text === 'console'
  const insideConsole = n => { for (let p = n; p; p = p.parent) { if (isConsoleCall(p)) return true; if (ts.isFunctionLike(p) || ts.isSourceFile(p)) return false } return false }
  const calleeName = c => { const t = c.expression.getText(sf); return ts.isPropertyAccessExpression(c.expression) ? c.expression.name.text : t }

  // ---- what a branch does with an error ----
  // The branch of `if (error)` handles it only if it does at least one of: throws; returns a value that contains the
  // error; calls something (not console.*) with the error, or an expression reading it, as an argument; calls a name
  // listed in checks.dberrors.notifiers. `return <call>` counts as `<call>; return`. The second and third are judged
  // per read of `error`, not here: a read of `error` in a returned value or a call argument is a reference of its own,
  // and useKind() calls it handled (a clause for it here could not change any result). A read inside the branch in any
  // other form (const m = error; last = error) is not handling: inErrorBranch(). What only this function sees in a
  // branch is a throw and a notifier.
  // -> 'handled' | 'console-only' | 'empty-branch' | 'return-only' (it returns or leaves, and does none of that) | 'no-handling'
  function branchKind(stmt) {
    const stmts = ts.isBlock(stmt) ? [...stmt.statements] : [stmt]
    let hadConsole = false, rest = []
    for (const s of stmts) {
      if (ts.isEmptyStatement(s)) continue
      if (ts.isExpressionStatement(s) && isConsoleCall(s.expression)) { hadConsole = true; continue }
      rest.push(s)
    }
    if (!rest.length) return hadConsole ? 'console-only' : 'empty-branch'
    let handled = false, exits = false
    ;(function w(x) {
      if (handled) return
      if (ts.isFunctionLike(x)) return   // a callback body does not throw or return for this branch
      if (ts.isThrowStatement(x)) { handled = true; return }
      if (ts.isReturnStatement(x) || ts.isBreakStatement(x) || ts.isContinueStatement(x)) exits = true
      if (ts.isCallExpression(x)) {
        if (isConsoleCall(x)) return
        if (notifiers.includes(calleeName(x))) { handled = true; return }
      }
      ts.forEachChild(x, w)
    })(stmt)
    if (handled) return 'handled'
    if (exits) return hadConsole && rest.every(s => ts.isReturnStatement(s) || ts.isBreakStatement(s) || ts.isContinueStatement(s)) ? 'console-only' : 'return-only'
    return 'no-handling'
  }
  // one reference to `error` (an identifier or the property access res.error) -> 'handled' | a non-handled kind
  // `isErr(node)`: is this node a read of the error this site is about (the variable, or res.error)
  function useKind(ref, isErr) {
    if (insideConsole(ref)) return 'console-only'
    for (let p = ref.parent, child = ref; p; child = p, p = p.parent) {
      if (ts.isFunctionLike(p) || ts.isSourceFile(p)) break
      if (ts.isIfStatement(p) && p.expression.pos <= ref.pos && ref.end <= p.expression.end) {
        let neg = false
        for (let q = ref.parent; q && q !== p; q = q.parent) if (ts.isPrefixUnaryExpression(q) && q.operator === ts.SyntaxKind.ExclamationToken) neg = !neg
        if (!neg) return branchKind(p.thenStatement)
        return p.elseStatement ? branchKind(p.elseStatement) : 'handled'   // `if (!err) {...}` with no else: read only to skip a step (a stated limit)
      }
    }
    return inErrorBranch(ref, isErr) === 'bad' ? 'no-handling' : 'handled'
  }
  // A read inside the error branch of an `if (error)` / `if (!error) ... else` counts only in one of the forms of the
  // rule: inside a throw, inside a returned value, or in an argument of a call other than console.*. Any other read
  // there (const m = error; last = error; error.message;) is not handling. A read outside any such branch counts.
  // -> 'ok' | 'bad' | null (not inside an error branch)
  function inErrorBranch(ref, isErr) {
    for (let child = ref, p = ref.parent; p; child = p, p = p.parent) {
      if (!ts.isIfStatement(p) || (child !== p.thenStatement && child !== p.elseStatement)) continue
      let first = null
      ;(function w(x) { if (first) return; if (isErr(x)) { first = x; return } ts.forEachChild(x, w) })(p.expression)
      if (!first) continue
      let neg = false
      for (let q = first.parent; q && q !== p; q = q.parent) if (ts.isPrefixUnaryExpression(q) && q.operator === ts.SyntaxKind.ExclamationToken) neg = !neg
      if (child !== (neg ? p.elseStatement : p.thenStatement)) return null   // the other branch of the same if: not an error branch
      for (let n = ref, c = null; n; c = n, n = n.parent) {
        if (ts.isThrowStatement(n) || (ts.isReturnStatement(n) && c && c === n.expression)) return 'ok'
        if (ts.isCallExpression(n) && c && n.arguments.includes(c) && !isConsoleCall(n)) return 'ok'
        if (n === child) break
      }
      return 'bad'
    }
    return null
  }
  const PRIO = ['return-only', 'no-handling', 'console-only', 'empty-branch', 'error-unread', 'passed-unhandled', 'result-no-error', 'destructure-no-error', 'data-only']
  const worst = forms => { for (const f of PRIO) if (forms.includes(f)) return f; return forms[0] || 'other' }
  const H = (f) => ({ h: true, f })
  const U = (f) => ({ h: false, f })
  const merge = list => { if (list.some(x => x.h)) return list.find(x => x.h); return U(worst(list.map(x => x.f))) }

  // the symbol of `error` bound in a pattern element
  function errAnalysis(nameNode) {
    const sym = symOf(nameNode), isErr = n => ts.isIdentifier(n) && symOf(n) === sym
    const refs = refsOf(nameNode)
    if (!refs.length) return U('error-unread')
    return merge(refs.map(r => { const k = useKind(r, isErr); return k === 'handled' ? H('error-read') : U(k) }))
  }
  function bindingForm(pat) {
    let errEl = null, rest = false
    for (const el of pat.elements) {
      if (el.dotDotDotToken) rest = true
      const pn = el.propertyName ? el.propertyName.getText(sf) : el.name.getText(sf)
      if (pn === 'error') errEl = el
    }
    if (!errEl) return rest ? H('rest-spread') : U('destructure-no-error')
    if (!ts.isIdentifier(errEl.name)) return H('error-nested')
    return errAnalysis(errEl.name)
  }
  const isHandlerCall = c => { const t = c.expression.getText(sf); const last = ts.isPropertyAccessExpression(c.expression) ? c.expression.name.text : t; return handlers.includes(t) || handlers.includes(last) }
  // a result stored in a variable
  function identForm(id, depth = 0) {
    const refs = refsOf(id)
    if (!refs.length) return U('result-no-error')
    const got = []
    for (const r of refs) {
      const p = r.parent
      if (ts.isPropertyAccessExpression(p) && p.expression === r) {
        if (p.name.text === 'error') { const rs = symOf(id), k = useKind(p, n => ts.isPropertyAccessExpression(n) && n.name.text === 'error' && ts.isIdentifier(n.expression) && symOf(n.expression) === rs); got.push(k === 'handled' ? H('res.error-read') : U(k)) }
        else got.push(U('result-no-error'))
      } else if (ts.isVariableDeclaration(p) && p.initializer === r && ts.isObjectBindingPattern(p.name)) {
        const f = bindingForm(p.name); got.push(f.h ? f : U(f.f === 'destructure-no-error' ? 'result-no-error' : f.f))
      } else if (ts.isVariableDeclaration(p) && p.initializer === r && ts.isIdentifier(p.name) && depth < 3) got.push(identForm(p.name, depth + 1))
      else if (ts.isReturnStatement(p) || ts.isShorthandPropertyAssignment(p) || ts.isPropertyAssignment(p) || (ts.isArrowFunction(p) && p.body === r)) got.push(H('returned'))
      else if (ts.isCallExpression(p) && p.arguments.includes(r)) got.push(isHandlerCall(p) ? H('handler') : U('passed-unhandled'))
      else got.push(U('result-no-error'))
    }
    return merge(got)
  }
  // outermost wrapped expression p (aw: awaited) -> {h, f}; null = a builder stored for later (judged where awaited)
  function classifyOuter(p, aw) {
    const par = p.parent
    if (ts.isExpressionStatement(par)) return U(aw ? 'bare-await' : 'unawaited')
    if (ts.isVoidExpression(par)) return U('unawaited')
    if (ts.isVariableDeclaration(par) && par.initializer === p) {
      if (!aw) return ts.isIdentifier(par.name) ? null : U('other')
      if (ts.isObjectBindingPattern(par.name)) return bindingForm(par.name)
      if (ts.isIdentifier(par.name)) return identForm(par.name)
      return U('other')
    }
    if (ts.isReturnStatement(par) || (ts.isArrowFunction(par) && par.body === p) || ts.isYieldExpression(par)) return H('returned')
    if (ts.isBinaryExpression(par) && par.operatorToken.kind === ts.SyntaxKind.EqualsToken && par.right === p) {
      if (ts.isIdentifier(par.left)) return aw ? identForm(par.left) : null
      return U('other')
    }
    if (ts.isCallExpression(par) && par.arguments.includes(p)) return isHandlerCall(par) ? H('handler') : U('passed-unhandled')
    if (ts.isPropertyAccessExpression(par) && par.expression === p) {
      const nm = par.name.text
      if (nm === 'then' && ts.isCallExpression(par.parent)) {
        const cb = par.parent.arguments[0]
        if (!cb || !ts.isFunctionLike(cb) || !cb.parameters.length) return U('then-no-error')
        const prm = cb.parameters[0]
        const f = ts.isObjectBindingPattern(prm.name) ? bindingForm(prm.name) : ts.isIdentifier(prm.name) ? identForm(prm.name) : U('other')
        return f.h ? f : U(f.f === 'destructure-no-error' || f.f === 'result-no-error' ? 'then-no-error' : f.f)
      }
      if (nm === 'error') return H('inline-.error')
      if (nm === 'data' || nm === 'count') return U('data-only')
      return U('other')
    }
    if (ts.isArrayLiteralExpression(par) && ts.isCallExpression(par.parent) && par.parent.expression.getText(sf) === 'Promise.all') {
      const call = par.parent, idx = par.elements.indexOf(p)
      const { n: pp, aw: a2 } = strip(call)
      if (ts.isVariableDeclaration(pp.parent) && pp.parent.initializer === pp && ts.isArrayBindingPattern(pp.parent.name)) {
        const el = pp.parent.name.elements[idx]
        if (!el || ts.isOmittedExpression(el)) return U('bare-await')
        const f = ts.isObjectBindingPattern(el.name) ? bindingForm(el.name) : ts.isIdentifier(el.name) ? identForm(el.name) : U('other')
        return f.h ? { h: true, f: 'promise-all:' + f.f } : U('promise-all:' + f.f)
      }
      const r = classifyOuter(pp, a2)
      if (!r) return U('other')
      return { h: r.h, f: 'promise-all:' + r.f }
    }
    return U('other')
  }
  // ---- naming ----
  const litArg = c => { const a = c.arguments && c.arguments[0]; return a && (ts.isStringLiteral(a) || ts.isNoSubstitutionTemplateLiteral(a)) ? a.text : null }
  function chainOf(top) {
    const segs = []; let cur = top
    while (cur) {
      if (ts.isCallExpression(cur) && ts.isPropertyAccessExpression(cur.expression)) {
        const nm = cur.expression.name.text, lit = litArg(cur)
        segs.push(nm + (/^(from|rpc|invoke)$/.test(nm) ? '(' + (lit !== null ? "'" + lit + "'" : '?') + ')' : ''))
        cur = cur.expression.expression; continue
      }
      if (ts.isPropertyAccessExpression(cur)) { segs.push(cur.name.text); cur = cur.expression; continue }
      if (ts.isParenthesizedExpression(cur) || ts.isNonNullExpression(cur) || ts.isAwaitExpression(cur)) { cur = cur.expression; continue }
      break
    }
    return segs.reverse()
  }
  const fnName = n => {
    for (let q = n.parent; q; q = q.parent) {
      if ((ts.isFunctionDeclaration(q) || ts.isMethodDeclaration(q) || ts.isFunctionExpression(q)) && q.name) return q.name.getText(sf)
      if ((ts.isArrowFunction(q) || ts.isFunctionExpression(q)) && q.parent) {
        if (ts.isVariableDeclaration(q.parent) && q.parent.initializer === q) return q.parent.name.getText(sf)
        if (ts.isPropertyAssignment(q.parent) && q.parent.initializer === q) return q.parent.name.getText(sf)
      }
    }
    return '(top level)'
  }
  const stmtLine = n => { let q = n; while (q.parent && !(q.kind >= ts.SyntaxKind.FirstStatement && q.kind <= ts.SyntaxKind.LastStatement)) q = q.parent; return lineOf(q) }
  const squash = s => s.replace(/\s+/g, ' ').slice(0, 60)

  function add(node, cat, how, chain, r, byName) {
    out.sites.push({ file: rel, line: lineOf(node), stmtLine: stmtLine(node), fn: fnName(node), chain, form: r.f, handled: r.h, cat, how, byName: !!byName })
  }
  const topOfChain = n => { // (a) the top: the parent does not continue the chain with another database result
    const par = n.parent
    return !(ts.isPropertyAccessExpression(par) && par.expression === n && ts.isCallExpression(par.parent) && par.parent.expression === par && isResultCall(par.parent))
  }
  // (b): E is awaited, then'd, or an element of Promise.all, and is not an (a) site itself
  function judgeB(E) {
    const e = unwrapDown(E)
    if (ts.isCallExpression(e) && isResultCall(e)) return
    if (!(ts.isCallExpression(e) || ts.isIdentifier(e) || ts.isPropertyAccessExpression(e) || ts.isElementAccessExpression(e))) return
    const t = chk.getTypeAtLocation(e)
    if (!t.getProperty('then') || !sbDeclared(t) || !hasDataError(t)) return
    const { n: p, aw } = strip(e)
    if (seenB.has(e)) return; seenB.add(e)
    const r = classifyOuter(p, aw)
    if (!r) return
    add(e, 'wrapper', 'type', squash(ts.isCallExpression(e) ? e.expression.getText(sf) + '()' : e.getText(sf)), r, false)
  }
  const seenB = new Set(), seenName = new Set()

  ;(function walk(n) {
    if (ts.isAwaitExpression(n)) judgeB(n.expression)
    if (ts.isCallExpression(n) && ts.isPropertyAccessExpression(n.expression) && n.expression.name.text === 'then') judgeB(n.expression.expression)
    if (ts.isCallExpression(n) && n.expression.getText(sf) === 'Promise.all' && n.arguments[0] && ts.isArrayLiteralExpression(n.arguments[0])) for (const el of n.arguments[0].elements) judgeB(el)
    const cat = isResultCall(n)
    if (cat && topOfChain(n)) {
      const segs = chainOf(n)
      const { n: p, aw } = strip(n)
      const r = segs.includes('throwOnError') ? H('throwOnError') : classifyOuter(p, aw)
      if (r) add(n, cat, 'type', segs.join('.'), r, false)
    } else if (!cat && ts.isCallExpression(n) && ts.isPropertyAccessExpression(n.expression) && /^(from|rpc)$/.test(n.expression.name.text) && (chk.getTypeAtLocation(n).flags & ts.TypeFlags.Any)) {
      let top = n
      while (ts.isPropertyAccessExpression(top.parent) && top.parent.expression === top && ts.isCallExpression(top.parent.parent) && top.parent.parent.expression === top.parent && !/^(then|catch|finally)$/.test(top.parent.name.text)) top = top.parent.parent
      if (!seenName.has(top)) {
        seenName.add(top)
        const segs = chainOf(top), { n: p, aw } = strip(top)
        const r = segs.includes('throwOnError') ? H('throwOnError') : classifyOuter(p, aw)
        if (r) add(top, 'untyped', 'name', segs.join('.'), r, true)
      }
    }
    ts.forEachChild(n, walk)
  })(sf)
}

fs.writeFileSync(outFile, JSON.stringify(out))
