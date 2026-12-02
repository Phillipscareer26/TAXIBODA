const m = {}; export default { getItem: async (k) => (window.__store || m)[k] ?? null, setItem: async (k, v) => { (window.__store || m)[k] = v; }, removeItem: async (k) => { delete m[k]; } };
