// Scriptable fake of supabase-js for Edge Function tests
export const state = { user: { id: 'u1' }, profile: { role: 'admin' }, payment: null, payouts: [], tokens: [], rpcs: [], updates: [], inserted: [], deleted: [] };
export function createClient() {
  return {
    auth: { getUser: async (t) => ({ data: { user: t === 'good' ? state.user : null } }) },
    rpc: async (n, a) => { state.rpcs.push([n, a]); return { data: n === 'dpo_confirm' ? true : null, error: null }; },
    from(t) {
      let op = 'select', filt = {}, payload, head = false;
      const b = {
        select(_c, o) { if (o?.head) head = true; return b; }, eq(c, v) { filt[c] = v; return b; }, in(c, v) { filt[c] = v; return b; }, limit() { return b; },
        insert(p) { op = 'insert'; payload = p; state.inserted.push([t, p]); return b; },
        update(p) { op = 'update'; payload = p; state.updates.push([t, p, { ...filt }]); return b; },
        delete() { op = 'delete'; return b; },
        maybeSingle() { b._one = 1; return b; }, single() { b._one = 1; return b; },
        then(res, rej) {
          let out;
          if (op === 'insert') out = { data: { id: 'pay-1', ...payload }, error: null };
          else if (op === 'delete') { state.deleted.push([t, { ...filt }]); out = { data: null, error: null }; }
          else if (op === 'update') out = { data: null, error: null };
          else if (t === 'profiles') out = { data: state.profile, error: null };
          else if (t === 'payments') out = { data: state.payment, error: null };
          else if (t === 'payouts') out = head ? { count: state.payouts.length, error: null } : { data: state.payouts, error: null };
          else if (t === 'push_tokens') out = { data: state.tokens.map((token) => ({ token })), error: null };
          else out = { data: null, error: null };
          return Promise.resolve(out).then(res, rej);
        },
      };
      return b;
    },
  };
}
