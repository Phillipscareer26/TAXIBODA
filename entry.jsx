import React from 'react';
import { createRoot } from 'react-dom/client';
import App from '/home/claude/tabo/app/App.js';
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
const origErr = console.error; console.error = (...a) => { window.__errors.push(a.map(String).join(' ').slice(0, 400)); };
createRoot(document.getElementById('root')).render(<App />);
