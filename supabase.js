// In-memory fake of the supabase-js surface the app uses. Fixtures come from window.__FIX__.
const F = () => window.__FIX__ || {};
const log = (kind, name, args) => (window.__calls = window.__calls || []).push({ kind, name, args });
function builder(table) {
  let mode = 'many', op = 'select', payload; const filters = [];
  const b = {
    select() { return b; }, eq(c, v) { filters.push((r) => r[c] === v); return b; }, neq(c, v) { filters.push((r) => r[c] !== v); return b; }, in(c, a) { filters.push((r) => a.includes(r[c])); return b; }, lte() { return b; }, or() { return b; },
    order() { return b; }, limit() { return b; }, not() { return b; },
    insert(p) { op = 'insert'; payload = p; log('insert', table, p); return b; },
    update(p) { op = 'update'; payload = p; log('update', table, p); return b; },
    upsert(p) { op = 'upsert'; payload = p; log('upsert', table, p); return b; },
    delete() { op = 'delete'; return b; },
    maybeSingle() { mode = 'one'; return b; }, single() { mode = 'one'; return b; },
    then(res, rej) {
      let rows = ((F().tables || {})[table] ?? []).filter((r) => filters.every((f) => f(r)));
      if (op === 'update') rows.forEach((r) => Object.assign(r, payload));
      if (op !== 'select') return Promise.resolve({ data: null, error: null }).then(res, rej);
      const out = mode === 'one' ? { data: rows[0] ?? null, error: null } : { data: rows, error: null, count: rows.length };
      return Promise.resolve(out).then(res, rej);
    },
  };
  return b;
}
export function createClient() {
  const sess = () => (F().signedOut ? null : { user: { id: 'u1', email: 'p@x.com' } });
  return {
    from: builder,
    rpc(name, args) {
      log('rpc', name, args);
      const r = (F().rpc || {})[name];
      const v = typeof r === 'function' ? r(args) : r;
      if (v && v.error) return Promise.resolve({ data: null, error: { message: v.error } });
      return Promise.resolve({ data: v === undefined ? null : v, error: null });
    },
    functions: { invoke: async (name, o) => { log('fn', name, o); const r = (F().fn || {})[name]; return r ? { data: r, error: null } : { data: null, error: { message: 'x', context: { json: async () => ({ error: 'not_configured' }) } } }; } },
    auth: {
      getSession: async () => ({ data: { session: sess() } }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
      signInWithPassword: async (a) => { log('auth', 'signIn', a); return { error: null }; },
      signUp: async (a) => { log('auth', 'signUp', a); return { data: { session: null }, error: null }; },
      signOut: async () => { log('auth', 'signOut'); },
    },
    channel() { const c = { on() { return c; }, subscribe() { return c; } }; return c; },
    removeChannel() {},
    storage: { from: () => ({ upload: async () => ({ error: null }) }) },
  };
}
