//
//  jinsb.m
//
//  The script gets a JSContext inside SpringBoard. JavaScriptCore can only call
//  methods an exported protocol lists, so one exported object, "the target",
//  stands in for all others: it forwards what it doesn't know to its
//  localObject, and its exported methods are -performSelector:withObject:
//  withObject: under other names and types. That method leaves the floating
//  point registers alone, so a call with numbers in them arrives complete.
//  Anything that doesn't fit into those registers goes through NSInvocation.
//
//  On an iPhone with memory tagging a heap address has a tag in its top bits,
//  and a JavaScript number has room for 53 bits: such an address comes out of
//  a script damaged, and using it ends SpringBoard. So a script's side only
//  sees addresses outside the heap: classes and selectors of the system, and
//  a piece of mapped memory that everything else is handed over in.
//

#import "jinsb.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/mman.h>
#import <sys/utsname.h>
#import <unistd.h>

static NSString * const kMarker = @"// @jinsb";
static NSString * const kRunningKey = @"JinsbScriptRunning";

#pragma mark - The script interface

// %s: the target's constants. Everything else is plain JavaScript.
static const char *const kPrelude = R"JS(
(function (K) {
'use strict';
const g = globalThis, t = g.__cyTarget, box = g.__cyBox;
delete g.__cyTarget; delete g.__cyBox;
const lines = [];
const log = text => { text = String(text); if (lines[lines.length - 1] !== text && lines.length < 200) lines.push(text); };

// ---- messages ----
// A class of the system, by its address. As an object JavaScriptCore would replace _UIThis with its superclass.
class Raw { constructor(address) { this.a = address; } }
const raws = new Map(), exact = n => n < 2 ** 53;
const raw = n => { let c = raws.get(n); if (!c) raws.set(n, c = new Raw(n)); return c; };
// An object between alloc and init, which JavaScriptCore must not touch. Its address is in K.memory, at `a`.
class At {
  constructor(c) { this.a = slots.pop(); if (!this.a) throw new Error('too many objects without init'); call(allocate, 'q', S['invokeWithTarget:'], c); call(allocate, 'q', S['getReturnValue:'], this.a); }
  done() { slots.push(this.a); }
}
const aim = x => {
  if (x instanceof Raw) t.cyqqq(K.setLocalObject, x.a, 0);
  else if (x instanceof At) { call(aimAt, 'q', S['setArgument:atIndex:'], x.a, 'q', 2); call(aimAt, 'q', S['invokeWithTarget:'], t, 'o'); }
  else t.setLocalObject(x);
};
const sels = new Map();
// 0 for a name no class of the system has as a method.
const sel = name => {
  let s = sels.get(name);
  if (s === undefined) { aim(name); s = t.cyqqq(K.selector, 0, 0); if (!exact(s)) s = 0; sels.set(name, s); }
  return s;
};
// The target answers what NSObject has itself. Those go to the real object by its own performSelector:.
const owned = new Map();
const isOwn = s => {
  let v = owned.get(s);
  if (v === undefined) { v = (t.cyiqq(K.respondsToSelector, s, 0) & 255) !== 0; owned.set(s, v); }
  return v;
};
// r: how the result comes back (q integer, i 32 bits, o object, d number, r four numbers). ta, tb: q or o.
const call = (x, r, s, a, ta = 'q', b, tb = 'q', d = null) => {
  if (a instanceof Raw) { a = a.a; ta = 'q'; } if (b instanceof Raw) { b = b.a; tb = 'q'; }
  if (ta === 'q') a = a || 0; if (tb === 'q') b = b || 0;      // an object left out is nil
  const own = isOwn(s); aim(x);
  if (own) return t['cy' + r + 'q' + ta](K.perform, s, a);
  return d ? t['cy' + r + ta + tb](s, a, b, ...d) : t['cy' + r + ta + tb](s, a, b);
};
const S = {}; for (const n of ['class', 'self', 'alloc', 'release', 'description', 'subviews', 'invoke', 'respondsToSelector:', '_typeString',
  'methodSignatureForSelector:', 'instancesRespondToSelector:', 'instanceMethodSignatureForSelector:', 'isKindOfClass:', 'isSubclassOfClass:',
  'stringWithUTF8String:', 'invocationWithMethodSignature:', 'setSelector:', 'setLocalObject:', 'getObjects:', 'dataWithBytes:length:', 'getBytes:length:',
  'dataUsingEncoding:', 'base64EncodedStringWithOptions:', 'valueWithBytes:objCType:', 'nonretainedObjectValue', 'retainArguments',
  'setArgument:atIndex:', 'invokeWithTarget:', 'getReturnValue:', 'valueForKey:']) if (!(S[n] = sel(n))) throw new Error('no ' + n);
const classNamed = name => { aim(name); const n = t.cyqqq(K.classNamed, 0, 0); if (exact(n)) return n ? raw(n) : null; aim(name); return t.cyoqq(K.classNamed, 0, 0); };
const NSObject = classNamed('NSObject'), NSString = classNamed('NSString'), NSInvocation = classNamed('NSInvocation'), NSDictionary = classNamed('NSDictionary'), NSValue = classNamed('NSValue'),
  NSData = classNamed('NSData'), CALayer = classNamed('CALayer'), UIView = classNamed('UIView');
const invocation = (sig, s) => { const inv = call(NSInvocation, 'o', S['invocationWithMethodSignature:'], sig, 'o'); call(inv, 'q', S['setSelector:'], s); return inv; };
const signature = (x, s) => call(x, 'o', S['methodSignatureForSelector:'], s);

// ---- memory outside the heap ----
const SIZE_OF_MEMORY = 65536, slots = []; let top = 16;
for (; top < 4096; top += 8) slots.push(K.memory + top);
const allocate = invocation(signature(NSObject, S.alloc), S.alloc), aimAt = invocation(call(classNamed('UIDragItem'), 'o', S['instanceMethodSignatureForSelector:'], S['setLocalObject:']), S['setLocalObject:']);
const room = n => { const at = K.memory + top; if (top + n > SIZE_OF_MEMORY) throw new RangeError('too much data for one call'); top += Math.ceil(n / 16) * 16; return at; };
// Bytes as the characters of a Latin-1 string (5).
const write = (at, bytes) => {
  let s = ''; for (const b of bytes) s += String.fromCharCode(b);
  call(call(s, 'o', S['dataUsingEncoding:'], 5), 'q', S['getBytes:length:'], at, 'q', bytes.length); return at;
};
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const read = (at, count) => {
  const s = call(call(NSData, 'o', S['dataWithBytes:length:'], at, 'q', count), 'o', S['base64EncodedStringWithOptions:'], 0).replace(/=+$/, ''), out = []; let n = 0, bits = 0;
  for (const c of s) { n = (n << 6 | B64.indexOf(c)) & 0xffffff; bits += 6; if (bits >= 8) { bits -= 8; out.push(n >> bits & 255); } }
  return new DataView(Uint8Array.from(out).buffer);
};
const zeros = n => write(room(n), new Uint8Array(n));
const objectType = write(K.memory, [64, 0]);              // "@"
const objectAt = at => call(call(NSValue, 'o', S['valueWithBytes:objCType:'], at, 'q', objectType), 'o', S.nonretainedObjectValue);
const isZero = at => { const v = read(at, 8); return !v.getUint32(0) && !v.getUint32(4); };
// The C string whose address is at `at`.
const textAt = at => {
  if (isZero(at)) return null;
  const inv = invocation(signature(NSString, S['stringWithUTF8String:']), S['stringWithUTF8String:']), out = room(8);
  call(inv, 'q', S['setArgument:atIndex:'], at, 'q', 2); call(inv, 'q', S['invokeWithTarget:'], NSString); call(inv, 'q', S['getReturnValue:'], out);
  return isZero(out) ? null : objectAt(out);
};
const isKind = (x, c) => (call(x, 'i', S['isKindOfClass:'], c, 'o') & 255) !== 0;

// ---- types ----
const SIZE = { c: 1, C: 1, B: 1, s: 2, S: 2, i: 4, I: 4, l: 4, L: 4, f: 4, q: 8, Q: 8, d: 8, '@': 8, '#': 8, ':': 8, '*': 8, '^': 8 };
// A method's types: its result, the object, the selector, then the arguments.
function typesOf(sig) {
  const s = call(sig, 'o', S._typeString), out = []; let i = 0;
  const one = () => {
    while ('rnNoORVAj'.includes(s[i])) i++;
    const c = s[i++], close = { '{': '}', '(': ')', '[': ']' }[c];
    if (c === '^') one();
    else if (close) { for (let depth = 1; depth && i < s.length; i++) if (s[i] === '"') i = s.indexOf('"', i + 1); else if (s[i] === c) depth++; else if (s[i] === close) depth--; }
    else if (c === '@' && s[i] === '?') { i++; if (s[i] === '<') { for (let depth = 0; i < s.length;) { if (s[i] === '<') depth++; else if (s[i] === '>') depth--; i++; if (!depth) break; } } }
    else if (c === '@' && s[i] === '"') i = s.indexOf('"', i + 1) + 1;
  };
  while (i < s.length) { const from = i; one(); out.push(s.slice(from, i).replace(/^[rnNoORVAj]+/, '')); while (/[-+\d]/.test(s[i] || '')) i++; }
  return out;
}
// The numbers in a struct type, with their places; null if it has anything else.
function fieldsOf(type) {
  const out = []; let i = 0;
  const one = at => {                         // -> [size, alignment]
    while ('rnNoORVA'.includes(type[i])) i++;
    if (type[i] !== '{') { const c = type[i++], n = 'cCBsSiIlLfqQd'.includes(c) && SIZE[c]; if (!n) return null; out.push({ c, at }); return [n, n]; }
    while (i < type.length && type[i] !== '=' && type[i] !== '}') i++;
    if (type[i++] !== '=') return null;
    let size = 0, align = 1;
    while (i < type.length && type[i] !== '}') {
      if (type[i] === '"') { i = type.indexOf('"', i + 1) + 1; continue; }
      const start = i, seen = out.length, probe = one(0); if (!probe) return null;
      size = Math.ceil(size / probe[1]) * probe[1]; out.length = seen; i = start; one(at + size);
      size += probe[0]; align = Math.max(align, probe[1]);
    }
    i++; return [Math.ceil(size / align) * align, align];
  };
  const whole = one(0); return whole && { list: out, size: whole[0] };
}
const F = new Float32Array(2), D = new Float64Array(F.buffer);
const floatIn = v => { F[0] = v; F[1] = 0; return D[0]; }, floatOut = v => { D[0] = v; return F[0]; };
const number = v => { const n = Number(v); if (Number.isNaN(n)) throw new TypeError('not a number: ' + v); return n; };
const integer = v => Math.trunc(number(v === null || v === undefined ? 0 : v));
const narrow = { B: v => (v & 255) !== 0, c: v => v << 24 >> 24, C: v => v & 255, s: v => v << 16 >> 16, S: v => v & 65535, i: v => v, l: v => v, I: v => v >>> 0, L: v => v >>> 0 };
const isCF = type => /^\^\{(CG(Color|Path|Image|Context|Font|Gradient|ColorSpace|Layer|DataProvider|Pattern|Shading)|__(CF|CT|IOSurface))/.test(type);

// ---- objects ----
const infos = new WeakMap(), proxies = new WeakMap();      // proxy -> {x, k}; object -> proxy
const isPlain = v => { const p = Object.getPrototypeOf(v); return p === Object.prototype || p === null; };
// An object of a private class, like a CGPath, looks plain as well. Only a copied NSDictionary is one.
const isReference = v => v !== null && (typeof v === 'object' || typeof v === 'function') && !Array.isArray(v) && !(v instanceof Date) && !(isPlain(v) && isKind(v, NSDictionary));
function lend(v, inner) {                    // JavaScript -> object
  if (v === null || v === undefined) return inner ? null : undefined;
  if (typeof v === 'function') throw new TypeError('a function cannot be given to a method');
  if (typeof v !== 'object') return v;
  const info = infos.get(v);
  if (info) {
    if (info.x instanceof At) throw new TypeError('used before its init method');
    if (inner && info.x instanceof Raw) return call(info.x, 'o', S.self);
    return info.x;
  }
  if (Array.isArray(v)) return v.map(e => lend(e, true));
  if (isPlain(v)) return Object.fromEntries(Object.entries(v).map(([k, e]) => [k, lend(e, true)]));
  return v;
}
function wrap(info) {
  const describe = () => String(call(info.x, 'o', S.description));
  const p = new Proxy({}, { get(_, k) {
    if (k === 'toString' || k === Symbol.toPrimitive) return describe;
    if (typeof k !== 'string' || k === 'then' || k === 'toJSON') return undefined;
    if (k === 'call') return (s, ...a) => send(info, String(s), a);
    return (...a) => send(info, k, a);
  } });
  infos.set(p, info); return p;
}
function take(v) {                           // object -> JavaScript
  if (v === null || v === undefined) return null;
  if (typeof v !== 'object' && typeof v !== 'function') return v;
  if (Array.isArray(v)) return v.map(take);
  if (v instanceof Raw) { let p = proxies.get(v); if (!p) { p = wrap({ x: v, k: null }); proxies.set(v, p); } return p; }
  if (v instanceof Date) return v;
  if (!proxies.has(v) && !isReference(v)) return Object.fromEntries(Object.entries(v).map(([k, e]) => [k, take(e)]));
  let p = proxies.get(v);
  if (!p) {
    const n = isClass(v) ? call(v, 'q', S.self) : 0;
    p = n && exact(n) ? take(raw(n)) : wrap({ x: v, k: null }); proxies.set(v, p);
  }
  return p;
}
// Methods are looked up once per class; "+" is the class itself, "-" its objects. A class made at run time has no
// exact address, so for those it is done each time.
const isClass = x => x instanceof Raw || (!(x instanceof At) && (call(x, 'i', S['respondsToSelector:'], S.alloc) & 255) !== 0);
const keyOf = info => {
  if (info.k === null) { const n = call(info.x, 'q', S.class); info.k = exact(n) ? (isClass(info.x) ? '+' : '-') + n : ''; }
  return info.k;
};

// ---- one method ----
// "_" stands for ":", as often as there are arguments; a name can have underscores of its own.
function selectorNames(name, n) {
  if (name.includes(':') || !n || !name.endsWith('_')) return [name];
  const base = [...name]; base[base.length - 1] = ':';
  const inner = []; let i = 0; while (base[i] === '_') i++;
  for (; i < base.length; i++) if (base[i] === '_') inner.push(i);
  if (inner.length < n - 1) return [base.join('')];
  const out = [];
  const pick = (from, left, chars) => {
    if (!left) { out.push(chars.join('')); return; }
    for (let j = from; j + left <= inner.length && out.length < 200; j++) { const c = [...chars]; c[inner[j]] = ':'; pick(j + 1, left - 1, c); }
  };
  pick(0, n - 1, base); return out;
}
const methods = new Map();
function methodFor(info, name, n) {
  const k = keyOf(info), key = k + ' ' + n + ' ' + name; let m = methods.get(key); if (m) return m;
  const fresh = info.x instanceof At, on = fresh ? info.cls : info.x;
  const responds = S[fresh ? 'instancesRespondToSelector:' : 'respondsToSelector:'], signatureFor = S[fresh ? 'instanceMethodSignatureForSelector:' : 'methodSignatureForSelector:'];
  const names = selectorNames(name, n), real = names.find(c => sel(c) && (call(on, 'i', responds, sel(c)) & 255) !== 0) || names[0];
  const sig = sel(real) ? call(on, 'o', signatureFor, sel(real)) : null; if (!sig) throw new TypeError('no method ' + real);
  const [ret, , , ...args] = typesOf(sig), count = args.length;
  if (count !== n) throw new TypeError(`${real} takes ${count} argument(s), ${n} given`);
  m = { name: real, s: sel(real), sig, args, ret, own: isOwn(sel(real)),
        fields: args.map(a => a[0] === '{' ? fieldsOf(a) : null), gives: /^_*(init|new|copy|mutableCopy)(?![a-z])/.test(real) };
  if (m.ret[0] === '{') m.retFields = fieldsOf(m.ret);
  m.retFour = m.retFields && m.retFields.list.length <= 4 && (m.retFields.list.every(f => f.c === 'd') || m.retFields.list.every(f => f.c === 'f'));
  m.direct = m.ret[0] === '{' ? m.retFour : m.ret[0] !== '*';
  if (k) methods.set(key, m);
  return m;
}
// One argument -> [slot, value...]: "o" an object, "q" integers, "d" numbers, "m" a struct for memory only.
const asClass = c => c instanceof Raw ? ['q', c.a] : ['o', c || undefined];
function convert(type, fields, v) {
  switch (type[0]) {
    case '@': if (type[1] !== '?') return asClass(lend(v)); if (v !== null && v !== undefined) throw new TypeError('a block cannot be given from a script'); return ['q', 0];
    case '#': return asClass(typeof v === 'string' ? classNamed(v) : lend(v));
    case ':': { if (v === null || v === undefined) return ['q', 0]; const s = sel(String(v)); if (!s) throw new TypeError('SpringBoard has no method ' + v); return ['q', s]; }
    case '*': { if (v === null || v === undefined) return ['q', 0]; const b = [...unescape(encodeURIComponent(String(v)))].map(c => c.charCodeAt(0)).concat(0); return ['q', write(room(b.length), b)]; }
    case '^': case '?': return v !== null && typeof v === 'object' ? asClass(lend(v)) : ['q', integer(v)];
    case 'd': return ['d', number(v)];
    case 'f': return ['d', floatIn(number(v))];
    case '{': {
      if (!fields || !Array.isArray(v) || v.length < fields.list.length) break;
      const n = fields.list.map((f, i) => number(v[i])), all = c => fields.list.every(f => c.includes(f.c));
      if (n.length <= 4 && all('d')) return ['d', ...n];
      if (n.length <= 4 && all('f')) return ['d', ...n.map(floatIn)];
      if (n.length <= 2 && all('qQ')) return ['q', ...n.map(Math.trunc)];
      return ['m', ...n];
    }
    default: if ('cislqCISLQB'.includes(type[0])) return ['q', typeof v === 'boolean' ? +v : integer(v)];
  }
  throw new TypeError(`an argument of type ${type} cannot be given from a script`);
}
function send(info, name, args) {
  const mark = top;
  try { return sendWithRoom(info, name, args); } finally { top = mark; }
}
function sendWithRoom(info, name, args) {
  const x = info.x;
  if (/^alloc(WithZone[_:])?$/.test(name) && isClass(x)) return wrap({ x: new At(x), k: keyOf(info).replace('+', '-'), cls: x });
  // A view in another view leaves its layer to the layer above. Taking that layer out frees it while the view
  // still uses it, and SpringBoard crashes (DuoBar does this to its label). Take the view out instead.
  if (name === 'removeFromSuperlayer' && !args.length && isKind(x, CALayer)) {
    const view = call(x, 'o', sel('delegate')); if (view && isReference(view) && isKind(view, UIView)) return send({ x: view, k: null }, 'removeFromSuperview', []);
  }
  const m = methodFor(info, name, args.length); checkKeys(m.name, x, args);
  const ints = [], floats = [], given = args.map((a, i) => convert(m.args[i], m.fields[i], a)); let fits = m.direct;
  for (const [slot, ...values] of given) {
    if (slot === 'm') fits = false; else if (slot === 'd') floats.push(...values); else for (const v of values) ints.push([slot, v]);
  }
  const c0 = m.ret[0]; let v;
  if (fits && ints.length <= (m.own ? 1 : 2) && floats.length <= (m.own ? 0 : 8)) {
    const [ta, a] = ints[0] || ['q', 0], [tb, b] = ints[1] || ['q', 0], c = m.ret[0];
    const r = c === '@' || isCF(m.ret) ? 'o' : narrow[c] ? 'i' : c === 'd' || c === 'f' ? 'd' : c === '{' ? 'r' : 'q';
    v = call(x, r, m.s, a, ta, b, tb, floats.length ? floats : null);
    if (c === '{') { v = [v.x, v.y, v.width, v.height].slice(0, m.retFields.list.length); if (m.retFields.list[0].c === 'f') v = v.map(floatOut); }
    else if (c === 'f') v = floatOut(v);
  } else v = invoke(m, x, given);
  if (c0 === '#' && typeof v === 'number') v = !v ? null : exact(v) ? raw(v) : given.length ? null : call(x, 'o', m.s);
  if (x instanceof At) { info.x = null; aim(undefined); x.done(); }
  return finish(m, v);
}
function finish(m, v) {
  const c = m.ret[0];
  if (c === 'v') return undefined;
  if (c === '@' || c === '#' || isCF(m.ret)) {
    // These methods hand their result over; JavaScriptCore has taken a reference of its own.
    if (m.gives && v && isReference(v)) call(v, 'q', S.release);
    return take(v);
  }
  if (narrow[c]) return narrow[c](v);
  if (c === '*') return v;
  if (c === ':') return v && exact(v) ? textAt(write(room(8), new Uint8Array(new BigInt64Array([BigInt(v)]).buffer))) : null;
  if (c === '^' && !exact(Math.abs(v))) return null;       // of no use to a script
  if (c === 'Q' && v < 0) return v + 2 ** 64;
  return v;
}

// ---- NSInvocation, for what doesn't fit ----
const PUT = { c: 'setInt8', C: 'setUint8', B: 'setUint8', s: 'setInt16', S: 'setUint16', i: 'setInt32', l: 'setInt32', I: 'setUint32', L: 'setUint32', f: 'setFloat32', d: 'setFloat64' };
const put = (view, c, at, v) => { if (PUT[c]) view[PUT[c]](at, v, true); else view.setBigInt64(at, BigInt(v), true); };
const get = (view, c, at) => PUT[c] ? view[PUT[c].replace('set', 'get')](at, true) : Number(view[c === 'Q' ? 'getBigUint64' : 'getBigInt64'](at, true));
const newHolder = () => cls('@CLASS@').alloc().initWithItemProvider_(cls('NSItemProvider').alloc().init());
// Where the addresses of these objects are; undefined is nil. JavaScriptCore makes a new NSString, NSNumber or
// NSArray for every call, so something has to hold on to them: `carrier` does, until it is used again.
let carrier = null;
function addresses(values) {
  carrier = carrier || newHolder(); const { x } = infos.get(carrier), at = zeros(8 * values.length + 8);
  call(x, 'q', S['setLocalObject:'], values.map(v => v === undefined ? null : v), 'o');
  x.cyqqq(S['getObjects:'], at, 0);
  return at;
}
function invoke(m, x, given) {
  const inv = invocation(m.sig, m.s), objects = addresses(given.map(g => g[0] === 'o' ? g[1] : undefined)), set = (at, i) => call(inv, 'q', S['setArgument:atIndex:'], at, 'q', i);
  given.forEach(([slot, ...values], i) => {
    if (slot === 'o') { if (values[0] !== undefined) set(objects + 8 * i, i + 2); return; }
    const fields = m.fields[i], view = new DataView(new ArrayBuffer(Math.max(16, fields ? fields.size : 0)));
    if (fields) fields.list.forEach((f, j) => put(view, f.c, f.at, slot === 'd' && f.c === 'f' ? floatOut(values[j]) : values[j]));
    else if (slot === 'd') view.setFloat64(0, values[0], true);          // a float's bits are already in place
    else view.setBigInt64(0, BigInt(values[0]), true);
    set(write(room(view.byteLength), new Uint8Array(view.buffer)), i + 2);
  });
  call(inv, 'q', S.retainArguments);           // the result, too
  if (x instanceof At) { set(x.a, 0); call(inv, 'q', S.invoke); } else call(inv, 'q', S['invokeWithTarget:'], x, 'o');
  const c = m.ret[0]; if (c === 'v') return undefined;
  const size = Math.max(16, m.retFields ? m.retFields.size : 0), at = zeros(size);
  call(inv, 'q', S['getReturnValue:'], at);
  if (c === '@' || c === '#' || isCF(m.ret)) return isZero(at) ? null : objectAt(at);
  if (c === '*') return textAt(at);
  const view = read(at, size);
  if (c === '{') { if (!m.retFields) throw new TypeError('a result of type ' + m.ret + ' cannot be read'); return m.retFields.list.map(f => f.c === 'B' ? get(view, 'B', f.at) !== 0 : get(view, f.c, f.at)); }
  return get(view, narrow[c] || c === 'f' || c === 'd' ? c : 'q', 0);
}

// A key an object doesn't have raises an exception nobody in SpringBoard catches. Such a call must not be made.
// shortcut: a key that is only an instance variable counts as missing; look it up with class_getInstanceVariable if a script needs one.
function checkKeys(name, x, args) {
  const set = name.startsWith('setValue:forKey'); if (!set && name !== 'valueForKey:' && name !== 'valueForKeyPath:') return;
  const key = String(args[set ? 1 : 0]), path = name.includes('KeyPath') ? key.split('.') : [key];
  for (let i = 0; i < path.length; i++) {
    if (x === null || x === undefined || isKind(x, CALayer)) return;
    const k = path[i], K = k.charAt(0).toUpperCase() + k.slice(1), last = i === path.length - 1;
    const names = set && last ? [`set${K}:`, `_set${K}:`] : [`get${K}`, k, `is${K}`, `_get${K}`, `_${k}`];
    if (!k || !names.some(n => sel(n) && (call(x, 'i', S['respondsToSelector:'], sel(n)) & 255) !== 0)) throw new TypeError(`no value for key "${k}"`);
    if (!last) x = call(x, 'o', S['valueForKey:'], k, 'o');
  }
}

// ---- what a script sees ----
const cls = name => take(classNamed(String(name)));
function views(name) {
  const c = classNamed(String(name)), found = [], kinds = new Map(); if (!c) return found;
  const walk = x => {
    const k = call(x, 'q', S.class); let is = kinds.get(k); if (is === undefined) { is = isKind(x, c); if (exact(k)) kinds.set(k, is); }
    if (is) found.push(take(x));
    for (const s of call(x, 'o', S.subviews) || []) walk(s);
  };
  for (const w of cls('UIWindow').allWindowsIncludingInternalWindows_onlyVisibleWindows_(true, false) || []) walk(infos.get(w).x);
  return found;
}
const describeError = e => {
  const line = e && (e instanceof SyntaxError ? e.line : (/tweak\.js:(\d+)/.exec(e.stack) || [])[1]);
  return line ? `${e} (line ${line})` : String(e);
};
const guard = (what, fn, ...a) => {
  try { return fn(...a); } catch (e) { log(`${what}: ${describeError(e)}`); return undefined; }
  finally { aim(undefined); }
};
const timers = new Set();
function timer(seconds, fn, repeats) {
  seconds = Math.max(0.02, Number(seconds) || 0);
  const stop = () => { if (timers.delete(stop)) nstimer.invalidate(); };
  const fire = () => { if (!repeats) timers.delete(stop); guard(repeats ? 'every' : 'after', fn); };
  // The invocation calls an object that forwards to the function.
  const holder = newHolder(), s = sel('callWithArguments:'), mark = top;
  infos.get(holder).x.cyanideFunction(fire);
  const inv = invocation(call(classNamed('JSValue'), 'o', S['instanceMethodSignatureForSelector:'], s), s);
  call(inv, 'q', sel('setTarget:'), infos.get(holder).x, 'o');
  call(inv, 'q', S['setArgument:atIndex:'], addresses([[]]), 'q', 2); call(inv, 'q', S.retainArguments); top = mark;
  const nstimer = cls('NSTimer').timerWithTimeInterval_invocation_repeats_(seconds, take(inv), repeats);
  nstimer.setTolerance_(seconds / 10);
  cls('NSRunLoop').mainRunLoop().addTimer_forMode_(nstimer, 'kCFRunLoopCommonModes');
  timers.add(stop); return stop;
}
// There is nothing to hook with. What a view does after its own void method without arguments, such as
// layoutSubviews, can as well be done a moment later: those run twice a second for the views on screen.
const LOOK = 0.5, FIND = 2;
const hooks = []; let looking = false;
function look() {
  const now = Date.now() / 1000;
  for (const h of hooks) guard(h.what, () => {
    if (now >= h.next) { h.views = views(h.cls); h.next = now + FIND; }
    for (const v of h.views) guard(h.what, h.fn, v, () => undefined);
  });
}
function hook(name, selector, fn) {
  name = String(name); selector = String(selector); const what = `hook ${name} ${selector}`, plain = name.replace(/^[+-]/, '');
  const c = classNamed(plain); if (!c) { log(`${what}: SpringBoard has no such class`); return false; }
  const sig = sel(selector) ? call(c, 'o', S['instanceMethodSignatureForSelector:'], sel(selector)) : null, types = sig ? typesOf(sig) : [];
  if (name[0] !== '+' && !sig) { log(`${what}: no such method`); return false; }
  const follows = name[0] !== '+' && types[0] === 'v' && types.length === 3 &&
    (call(c, 'i', S['isSubclassOfClass:'], UIView, 'o') & 255) !== 0;
  if (!follows) { log(`${what}: skipped. Cyanide can only follow a view's methods without arguments and result, such as layoutSubviews`); return false; }
  hooks.push({ what, cls: plain, fn, views: [], next: 0 });
  if (!looking) { looking = true; timer(0.02, look, false); timer(LOOK, look, true); }
  return true;
}
let prefs = {}, running = null; const onPrefs = [], onSwitch = [], gone = new Map();
function whenGone(obj, selector, arg) {
  if (!infos.has(obj)) return;
  // shortcut: only the last 300 are kept, so views that are gone don't pile up; raise it if a script changes more at once.
  let m = gone.get(obj); gone.delete(obj); gone.set(obj, m = m || new Map()); m.set(String(selector), Number(arg) || 0);
  if (gone.size > 300) gone.delete(gone.keys().next().value);
}
Object.assign(g, {
  cls, views, hook, whenGone,
  after: (seconds, fn) => { timer(seconds, fn, false); }, every: (seconds, fn) => timer(seconds, fn, true),
  pref: key => { const v = prefs[String(key)]; return v === undefined ? null : v; },
  onPrefs: fn => { onPrefs.push(fn); }, onSwitch: fn => { onSwitch.push(fn); },
  log: (...a) => log(a.map(x => typeof x === 'string' ? x : infos.has(x) ? String(x) : JSON.stringify(x)).join(' ')),
});

// ---- Cyanide's side: a request and its answer travel as JSON in `box` ----
const requests = {
  start(q) {
    const screen = cls('UIScreen').mainScreen(), [, , width, height] = screen.bounds();
    g.device = { ...q.device, width, height, scale: screen.scale() };
    prefs = q.prefs; running = q.id; // Unlike eval(), this way errors come with their line. They are thrown here.
    call(infos.get(cls('JSContext').currentContext()).x, 'q', sel('evaluateScript:withSourceURL:'), q.script, 'o', call(classNamed('NSURL'), 'o', sel('URLWithString:'), 'tweak.js', 'o'), 'o');
  },
  prefs(q) { if (q.id !== running) throw new Error('another script is running'); prefs = q.prefs; for (const fn of onPrefs) guard('onPrefs', fn); },
  log() {},
  stop() {
    running = null; hooks.length = 0;
    for (const fn of onSwitch) guard('onSwitch', fn, false);
    for (const [obj, m] of gone) for (const [s, arg] of m) guard('whenGone', () => send(infos.get(obj), s, s.includes(':') ? [arg] : []));
    gone.clear(); for (const stop of [...timers]) guard('stop', stop);
  },
};
g.__cyanide = () => {
  const answer = {};
  try { const q = JSON.parse(box.cyoqq(K.localObject, 0, 0)); requests[q.do](q); } catch (e) { answer.error = describeError(e); }
  aim(undefined); answer.log = lines.splice(0).map(l => l.slice(0, 300));
  // Cyanide reads this back into a fixed buffer.
  const ascii = () => JSON.stringify(answer).replace(/[^\x20-\x7e]/g, c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));
  while (ascii().length > 4000 && answer.log.length) answer.log.pop();
  box.setLocalObject(ascii());
};
})(%s);
)JS";

#pragma mark - The bridge in SpringBoard

// The target's class only adds that performSelector:... is forwarded as well.
// Without it, a holder is an object like any other and can be handled as one.
#define CY_HOLDER "CyanideScriptHolderV1"
#define CY_TARGET "CyanideScriptTargetV1"
#define CY_PROTOCOL "CyanideScriptExportsV1"
// Methods of NSInvocation that NSString doesn't have: NSSelectorFromString and NSClassFromString.
#define CY_TO_SELECTOR "selector"
#define CY_TO_CLASS "invokeWithTarget:"

static uint64_t cy_c(const char *function, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e)
{
    return r_dlsym_call(R_TIMEOUT, function, a, b, c, d, e, 0, 0, 0);
}

static uint64_t cy_named(const char *function, const char *name)
{
    uint64_t s = r_alloc_str(name);
    uint64_t v = s ? cy_c(function, s, 0, 0, 0, 0) : 0;
    r_free(s);
    return v;
}

static uint64_t cy_symbol(const char *name)
{
    uint64_t s = r_alloc_str(name);
    uint64_t v = s ? cy_c("dlsym", (uint64_t)-2, s, 0, 0, 0) : 0;
    r_free(s);
    return v;
}

// JavaScriptCore reads argument types from a protocol's extended method types.
// The compiler fills those in; for a protocol made at run time they are set
// here, in protocol_t's layout (objc-runtime-new.h), unchanged since 2013.
static bool cy_set_extended_types(uint64_t protocol, uint64_t types, uint64_t firstSel, uint64_t firstType)
{
    uint32_t size = 0;
    uint64_t old = 1;
    if (!remote_read(protocol + 64, &size, sizeof(size)) || size < 80 || size > 256 ||
        !remote_read(protocol + 72, &old, sizeof(old)) || old != 0 ||
        !remote_write(protocol + 72, &types, sizeof(types))) return false;
    return cy_c("_protocol_getMethodTypeEncoding", protocol, firstSel, 1, 1, 0) == firstType;
}

// The exported class, made once per SpringBoard. 0 if anything isn't as expected.
static uint64_t cy_holder_class(void)
{
    uint64_t made = cy_named("objc_lookUpClass", CY_HOLDER);
    if (made) return made;

    uint64_t base = r_class("UIDragItem"), object = r_class("NSObject"), string = r_class("NSString");
    uint64_t exports = cy_named("objc_getProtocol", "JSExport");
    uint64_t performSel = r_sel("performSelector:withObject:withObject:"), forwardSel = r_sel("forwardingTargetForSelector:");
    uint64_t setSel = r_sel("setLocalObject:");
    if (!base || !object || !string || !exports || !performSel || !forwardSel || !setSel || !r_sel("localObject")) return 0;
    uint64_t perform = cy_c("class_getMethodImplementation", object, performSel, 0, 0, 0);
    uint64_t forward = cy_c("class_getMethodImplementation", object, r_sel("cyanideNotAMethod"), 0, 0, 0);
    uint64_t getter = cy_c("class_getMethodImplementation", base, r_sel("localObject"), 0, 0, 0);
    uint64_t setter = cy_c("class_getMethodImplementation", base, setSel, 0, 0, 0);
    uint64_t toSelector = cy_symbol("NSSelectorFromString"), toClass = cy_symbol("NSClassFromString");
    if (!perform || !forward || !getter || !setter || getter == forward || setter == forward || !toSelector || !toClass) return 0;

    // Names and types in one block, so it takes one write. The types stay in use.
    NSMutableData *blob = [NSMutableData data];
    NSMutableArray<NSNumber *> *places = [NSMutableArray array];
    void (^add)(NSString *) = ^(NSString *s) { [places addObject:@(blob.length)]; [blob appendBytes:s.UTF8String length:strlen(s.UTF8String) + 1]; };
    add(@"setLocalObject:"); add(@"v0@0:0@0");
    add(@"cyanideFunction:"); add(@"v0@0:0@\"JSValue\"0");
    NSDictionary *results = @{ @"q": @"q", @"i": @"i", @"o": @"@", @"d": @"d", @"r": @"{CGRect={CGPoint=dd}{CGSize=dd}}" };
    for (NSString *r in results) for (NSString *args in @[ @"qq", @"qo", @"oq", @"oo" ]) {
        add([NSString stringWithFormat:@"cy%@%@:::::::::::", r, args]);
        add([NSString stringWithFormat:@"%@0@0:0q0%@0%@0d0d0d0d0d0d0d0d0", results[r],
             [args characterAtIndex:0] == 'q' ? @"q" : @"@", [args characterAtIndex:1] == 'q' ? @"q" : @"@"]);
    }
    add(@"@0@0:0:0"); add(@"q0@0:0"); add(@"@0@0:0");
    const NSUInteger methods = (places.count - 3) / 2;
    uint64_t at = cy_c("malloc", blob.length, 0, 0, 0, 0), types = cy_c("calloc", methods, 8, 0, 0, 0);
    if (!at || !types || !remote_write(at, blob.bytes, blob.length)) return 0;
    uint64_t (^place)(NSUInteger) = ^(NSUInteger i) { return at + places[i].unsignedLongLongValue; };

    uint64_t name = r_alloc_str(CY_PROTOCOL);
    uint64_t protocol = name ? cy_c("objc_getProtocol", name, 0, 0, 0, 0) : 0;
    const bool newProtocol = !protocol;
    if (newProtocol) protocol = cy_c("objc_allocateProtocol", name, 0, 0, 0, 0);
    r_free(name);
    name = r_alloc_str(CY_HOLDER);
    uint64_t cls = protocol && name ? cy_c("objc_allocateClassPair", base, name, 0, 0, 0) : 0;
    r_free(name);
    if (!cls) return 0;

    if (newProtocol) cy_c("protocol_addProtocol", protocol, exports, 0, 0, 0);
    uint64_t list[32] = {0}, first = 0;
    bool ok = methods <= 32;
    for (NSUInteger i = 0; ok && i < methods; i++) {
        uint64_t sel = cy_c("sel_registerName", place(2 * i), 0, 0, 0, 0), type = place(2 * i + 1);
        if (!sel) { ok = false; break; }
        if (!i) first = sel;
        list[i] = type;
        // The first one is UIDragItem's own.
        if (i) ok = (cy_c("class_addMethod", cls, sel, i == 1 ? setter : perform, type, 0) & 0xff) != 0;
        if (newProtocol) cy_c("protocol_addMethodDescription", protocol, sel, type, 1, 1);
    }
    const NSUInteger rest = 2 * methods;
    ok = ok && (cy_c("class_addMethod", cls, forwardSel, getter, place(rest), 0) & 0xff) != 0;
    // Under names of the system's: a new name would be on the heap. These two
    // may be there from an earlier try.
    cy_c("class_addMethod", string, r_sel(CY_TO_SELECTOR), toSelector, place(rest + 1), 0);
    cy_c("class_addMethod", string, r_sel(CY_TO_CLASS), toClass, place(rest + 2), 0);
    ok = ok && cy_c("class_getMethodImplementation", string, r_sel(CY_TO_SELECTOR), 0, 0, 0) == toSelector &&
         cy_c("class_getMethodImplementation", string, r_sel(CY_TO_CLASS), 0, 0, 0) == toClass;
    if (ok && newProtocol) {
        cy_c("objc_registerProtocol", protocol, 0, 0, 0, 0);
        ok = remote_write(types, list, methods * 8) && cy_set_extended_types(protocol, types, first, list[0]);
    }
    if (!ok || !(cy_c("class_addProtocol", cls, protocol, 0, 0, 0) & 0xff)) {
        cy_c("objc_disposeClassPair", cls, 0, 0, 0, 0);
        return 0;
    }
    cy_c("objc_registerClassPair", cls, 0, 0, 0, 0);
    return cls;
}

static uint64_t cy_target_class(void)
{
    uint64_t made = cy_named("objc_lookUpClass", CY_TARGET);
    if (made) return made;
    uint64_t holder = cy_holder_class(), name = r_alloc_str(CY_TARGET), types = r_alloc_str("@0@0:0:0@0@0");
    uint64_t cls = holder && name ? cy_c("objc_allocateClassPair", holder, name, 0, 0, 0) : 0;
    uint64_t forward = cy_c("class_getMethodImplementation", r_class("NSObject"), r_sel("cyanideNotAMethod"), 0, 0, 0);
    if (cls && forward && types) {
        cy_c("class_addMethod", cls, r_sel("performSelector:withObject:withObject:"), forward, types, 0);
        cy_c("objc_registerClassPair", cls, 0, 0, 0, 0);
        made = cls;
    }
    r_free(name);
    r_free(types);
    return made;
}

static uint64_t cy_new_target(uint64_t cls)
{
    uint64_t provider = r_msg2_main(r_class("NSItemProvider"), "new", 0, 0, 0, 0);
    uint64_t made = provider ? r_msg2_main(r_msg2_main(cls, "alloc", 0, 0, 0, 0), "initWithItemProvider:", provider, 0, 0, 0) : 0;
    if (provider) r_release(provider);
    return made;
}

// On iOS 27 a write goes over in pieces of 80 bytes and a read in pieces of 16,
// so a long text is sent compressed. Retained.
static uint64_t cy_string(NSString *text)
{
    NSData *plain = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSData *packed = plain.length > 500 ? [plain compressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil] : nil;
    if (!packed) return r_nsstr_retained(text.UTF8String);
    uint64_t bytes = cy_c("malloc", packed.length, 0, 0, 0, 0), data = 0, string = 0;
    if (bytes && remote_write(bytes, packed.bytes, packed.length))
        data = r_msg2(r_msg2(r_class("NSData"), "alloc", 0, 0, 0, 0), "initWithBytes:length:", bytes, packed.length, 0, 0);
    r_free(bytes);
    if (!r_is_objc_ptr(data)) return 0;
    uint64_t raw = r_msg2(data, "decompressedDataUsingAlgorithm:error:", NSDataCompressionAlgorithmZlib, 0, 0, 0);
    if (r_is_objc_ptr(raw))
        string = r_msg2(r_msg2(r_class("NSString"), "alloc", 0, 0, 0, 0), "initWithData:encoding:", raw, NSUTF8StringEncoding, 0, 0);
    r_release(data);
    return r_is_objc_ptr(string) ? string : 0;
}

static bool cy_evaluate(uint64_t context, NSString *script)
{
    uint64_t s = cy_string(script);
    if (!s) return false;
    r_msg2_main(context, "evaluateScript:", s, 0, 0, 0);
    const bool ok = r_last_main_ok();
    r_release(s);
    return ok;
}

static void cy_set_global(uint64_t context, const char *name, uint64_t object)
{
    uint64_t key = r_nsstr_retained(name);
    r_msg2_main(context, "setObject:forKeyedSubscript:", object, key, 0, 0);
    if (key) r_release(key);
}

// The running script's context and mailbox hang on the JSContext class.
static uint64_t cy_association(const char *key) { return cy_c("objc_getAssociatedObject", r_class("JSContext"), r_sel(key), 0, 0, 0); }
static void cy_associate(const char *key, uint64_t object) { cy_c("objc_setAssociatedObject", r_class("JSContext"), r_sel(key), object, 0x301, 0); }

static bool cy_ask(NSDictionary *question)
{
    uint64_t context = cy_association("cyanideContext"), box = cy_association("cyanideBox");
    NSData *json = [NSJSONSerialization dataWithJSONObject:question options:0 error:nil];
    if (!context || !box || !json) return false;
    uint64_t s = cy_string([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]);
    if (!s) return false;
    r_msg2_main(box, "setLocalObject:", s, 0, 0, 0);
    r_release(s);
    if (!cy_evaluate(context, @"__cyanide()")) return false;

    char text[4096];
    uint64_t answer = r_msg2_main_retained(box, "localObject");
    NSDictionary *said = nil;
    uint64_t characters = answer ? r_msg2(answer, "UTF8String", 0, 0, 0, 0) : 0;
    if (characters && remote_read_string(characters, text, sizeof(text)))
        said = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:nil];
    if (answer) r_release(answer);
    if (![said isKindOfClass:NSDictionary.class] || !said[@"log"]) return false;
    for (id line in said[@"log"]) log_user("[JS] %s\n", [line description].UTF8String);
    if (said[@"error"] && ![question[@"do"] isEqual:@"prefs"]) log_user("[JS ERROR] %s\n", [said[@"error"] description].UTF8String);
    return !said[@"error"];
}

static bool cy_open(void)
{
    uint64_t path = r_alloc_str("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore");
    if (path) cy_c("dlopen", path, RTLD_NOW, 0, 0, 0);
    r_free(path);
    uint64_t contextClass = r_class("JSContext"), cls = contextClass ? cy_target_class() : 0;
    if (!cls) return false;

    // Once per SpringBoard: a script that is being stopped may still use it.
    uint64_t memory = cy_association("cyanideMemory");
    if (!memory) {
        memory = cy_c("mmap", 0, 65536, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, (uint64_t)-1);
        if (!memory || memory >= 1ULL << 53) return false;
        cy_c("objc_setAssociatedObject", contextClass, r_sel("cyanideMemory"), memory, 0 /* only the address */, 0);
    }
    uint64_t constants[] = { r_sel(CY_TO_SELECTOR), r_sel(CY_TO_CLASS), r_sel("performSelector:withObject:withObject:"),
                             r_sel("setLocalObject:"), r_sel("localObject"), r_sel("respondsToSelector:") };
    for (int i = 0; i < 6; i++) if (!constants[i] || constants[i] >= 1ULL << 53) return false;

    uint64_t context = r_msg2_main(contextClass, "new", 0, 0, 0, 0), target = cy_new_target(cls), box = cy_new_target(cls);
    bool ok = context && target && box;
    if (ok) {
        cy_set_global(context, "__cyTarget", target);
        cy_set_global(context, "__cyBox", box);
        NSString *K = [NSString stringWithFormat:@"{memory:%llu,selector:%llu,classNamed:%llu,perform:%llu,setLocalObject:%llu,localObject:%llu,respondsToSelector:%llu}",
                       memory, constants[0], constants[1], constants[2], constants[3], constants[4], constants[5]];
        NSString *prelude = [[@(kPrelude) stringByReplacingOccurrencesOfString:@"@CLASS@" withString:@CY_HOLDER]
                             stringByReplacingOccurrencesOfString:@"})(%s);" withString:[NSString stringWithFormat:@"})(%@);", K]];
        ok = cy_evaluate(context, prelude);
        cy_associate("cyanideContext", context);
        cy_associate("cyanideBox", box);
        ok = ok && cy_ask(@{ @"do": @"log" });
    }
    if (context) r_release(context);
    if (target) r_release(target);
    if (box) r_release(box);
    return ok;
}

static void cy_close(void)
{
    cy_associate("cyanideBox", 0);
    cy_associate("cyanideContext", 0);
}

#pragma mark - Scripts

BOOL jinsb_is_script(NSString *script)
{
    return [script isKindOfClass:NSString.class] && [script hasPrefix:kMarker];
}

static NSDictionary *jinsb_details(NSString *script)
{
    NSString *line = [script componentsSeparatedByString:@"\n"].firstObject;
    NSData *json = [[line substringFromIndex:MIN(kMarker.length, line.length)] dataUsingEncoding:NSUTF8StringEncoding];
    id details = json.length ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    return [details isKindOfClass:NSDictionary.class] ? details : @{};
}

// Settings are saved as text; a script gets them in their own type.
static NSDictionary *jinsb_typed_values(NSString *script, NSDictionary<NSString *, NSString *> *values)
{
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSDictionary *pref in jinsb_details(script)[@"prefs"]) {
        NSString *key = pref[@"key"], *kind = pref[@"kind"], *saved = [values[key] isKindOfClass:NSString.class] ? values[key] : nil;
        if (!key || !pref[@"default"]) continue;
        out[key] = !saved ? pref[@"default"] :
            [kind isEqualToString:@"switch"] ? @(saved.boolValue) :
            [kind isEqualToString:@"slider"] ? @(saved.doubleValue) : saved;
    }
    return out;
}

static NSString *jinsb_sha256(NSData *data)
{
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", hash[i]];
    return hex;
}

static NSString *jinsb_model(void)
{
    struct utsname system;
    uname(&system);
    return @(system.machine);
}

static NSString *jinsb_system(void)
{
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    return [NSString stringWithFormat:v.patchVersion ? @"%ld.%ld.%ld" : @"%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
}

static BOOL jinsb_device_is_duo(void) { return [jinsb_model() isEqualToString:@"iPhone19,4"]; }

bool jinsb_is_running(void)
{
    return [NSUserDefaults.standardUserDefaults boolForKey:kRunningKey];
}

bool jinsb_apply_in_session(NSString *script, NSDictionary<NSString *, NSString *> *values)
{
    NSString *identifier = jinsb_sha256([script dataUsingEncoding:NSUTF8StringEncoding]);
    NSDictionary *prefs = jinsb_typed_values(script, values);
    if (cy_association("cyanideContext")) {
        if (cy_ask(@{ @"do": @"prefs", @"id": identifier, @"prefs": prefs })) {
            log_user("[JS Engine] The script is running; its settings were updated.\n");
            return true;
        }
        if (!jinsb_stop_in_session()) return false;
    }

    if (!cy_open()) {
        log_user("[JS Engine] SpringBoard couldn't be prepared for this script.\n");
        cy_close();
        return false;
    }
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kRunningKey];
    bool ok = cy_ask(@{ @"do": @"start", @"id": identifier, @"prefs": prefs, @"script": script,
                        @"device": @{ @"model": jinsb_model(), @"system": jinsb_system(),
                                      @"duo": @(jinsb_device_is_duo()) } });
    if (!ok) {
        jinsb_stop_in_session();
        return false;
    }
    // Scripts often begin after a second or two. What they say then belongs into this log.
    usleep(2000000);
    cy_ask(@{ @"do": @"log" });
    log_user("[JS Engine] The script runs in SpringBoard now. Cyanide can be closed.\n");
    return true;
}

bool jinsb_stop_in_session(void)
{
    bool ok = true;
    if (r_class("JSContext") && cy_association("cyanideContext")) {
        ok = cy_ask(@{ @"do": @"stop" });
        cy_close();
        log_user("[JS Engine] The script in SpringBoard was stopped.\n");
    }
    if (r_last_call_ok()) [NSUserDefaults.standardUserDefaults setBool:NO forKey:kRunningKey];
    return ok;
}

#pragma mark - Packages

static NSString *jinsb_text(id value) { return [value isKindOfClass:NSString.class] ? value : [value isKindOfClass:NSNumber.class] ? [value stringValue] : @""; }

NSString *jinsb_wrong_device_reason(NSString *only)
{
    if ([only isEqualToString:@"duo"] && !jinsb_device_is_duo()) return @"This tweak is only for iPhone Duo.";
    if ([only isEqualToString:@"bar"] && jinsb_device_is_duo()) return @"This tweak isn't made for iPhone Duo.";
    return nil;
}

NSArray<NSDictionary *> *jinsb_tweaks_from_packages(NSArray *packages, NSString *repoURL)
{
    NSMutableArray *tweaks = [NSMutableArray array];
    for (NSDictionary *package in packages) {
        if (![package isKindOfClass:NSDictionary.class]) continue;
        NSString *file = jinsb_text(package[@"file"]), *hash = jinsb_text(package[@"sha256"]).lowercaseString;
        NSString *url = file.length ? [NSURL URLWithString:file relativeToURL:[NSURL URLWithString:repoURL]].absoluteURL.absoluteString : nil;
        if (!url || hash.length != 64) {
            log_user("[RepoTweaks] Skipping %s: its package has no file or checksum.\n", jinsb_text(package[@"id"]).UTF8String);
            continue;
        }
        NSMutableDictionary *tweak = [@{ @"scriptURL": url, @"sha256": hash } mutableCopy];
        for (NSString *key in @[ @"id", @"name", @"version", @"author", @"description", @"only" ]) tweak[key] = jinsb_text(package[key]);
        [tweaks addObject:tweak];
    }
    return tweaks;
}

NSString *jinsb_script_from_package(NSData *data, NSDictionary *tweak, NSString *__autoreleasing *error)
{
    NSString *(^refuse)(NSString *) = ^NSString *(NSString *why) { if (error) *error = why; return nil; };
    if (tweak && ![jinsb_sha256(data) isEqualToString:tweak[@"sha256"]]) return refuse(@"its checksum doesn't match the source's.");
    NSDictionary *package = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![package isKindOfClass:NSDictionary.class] || ![package[@"script"] isKindOfClass:NSString.class] || ![package[@"script"] length])
        return refuse(@"it isn't a jinsb package.");
    if (tweak && ![jinsb_text(package[@"id"]) isEqualToString:tweak[@"id"]]) return refuse(@"it is another package.");

    // In a "@param" line "|" and line ends have a meaning.
    NSCharacterSet *marks = [NSCharacterSet characterSetWithCharactersInString:@"|\n\r"];
    NSString *(^plain)(NSString *) = ^(NSString *s) { return [[s componentsSeparatedByCharactersInSet:marks] componentsJoinedByString:@" "]; };
    NSMutableArray *prefs = [NSMutableArray array];
    NSMutableString *lines = [NSMutableString string];
    for (NSDictionary *pref in [package[@"prefs"] isKindOfClass:NSArray.class] ? package[@"prefs"] : @[]) {
        if (![pref isKindOfClass:NSDictionary.class]) continue;
        NSString *key = jinsb_text(pref[@"key"]), *title = plain(jinsb_text(pref[@"title"])), *kind = jinsb_text(pref[@"kind"]);
        id fallback = pref[@"default"];
        const BOOL isNumber = [fallback isKindOfClass:NSNumber.class];
        if ([kind isEqualToString:@"note"]) {
            [lines appendFormat:@"// @param: note | note%lu | %@ | \n", (unsigned long)prefs.count, title];
            [prefs addObject:@{ @"kind": kind }];
            continue;
        }
        if (!key.length || [key rangeOfCharacterFromSet:marks].location != NSNotFound) continue;
        if ([kind isEqualToString:@"switch"]) {
            fallback = isNumber && [fallback boolValue] ? @YES : @NO;
            [lines appendFormat:@"// @param: switch | %@ | %@ | %@\n", key, title, [fallback boolValue] ? @"true" : @"false"];
        } else if ([kind isEqualToString:@"slider"]) {
            fallback = isNumber ? fallback : @0;
            [lines appendFormat:@"// @param: slider | %@ | %@ | %@ | %g-%g | %g\n", key, title, fallback,
             jinsb_text(pref[@"min"]).doubleValue, pref[@"max"] ? jinsb_text(pref[@"max"]).doubleValue : 1.0, jinsb_text(pref[@"step"]).doubleValue];
        } else if ([kind isEqualToString:@"choice"] && [pref[@"options"] isKindOfClass:NSArray.class]) {
            NSMutableArray *options = [NSMutableArray array];
            for (id option in pref[@"options"]) [options addObject:plain(jinsb_text(option))];
            fallback = plain(jinsb_text(fallback));
            NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:options options:0 error:nil] encoding:NSUTF8StringEncoding];
            [lines appendFormat:@"// @param: choice | %@ | %@ | %@ | %@\n", key, title, fallback, json];
        } else if ([kind isEqualToString:@"text"]) {
            fallback = plain(jinsb_text(fallback));
            [lines appendFormat:@"// @param: text | %@ | %@ | %@\n", key, title, fallback];
        } else continue;
        [prefs addObject:@{ @"key": key, @"kind": kind, @"default": fallback }];
    }
    NSData *details = [NSJSONSerialization dataWithJSONObject:@{ @"id": jinsb_text(package[@"id"]), @"prefs": prefs } options:NSJSONWritingSortedKeys error:nil];
    return [NSString stringWithFormat:@"%@ %@\n%@%@", kMarker, [[NSString alloc] initWithData:details encoding:NSUTF8StringEncoding], lines, package[@"script"]];
}
