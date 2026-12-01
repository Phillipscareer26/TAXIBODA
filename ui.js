import React from 'react';
import { Text, TouchableOpacity, View, StyleSheet, ActivityIndicator } from 'react-native';

export const C = { bg: '#FFFFFF', ink: '#111111', brand: '#F5B301', soft: '#F4F4F4', mute: '#6B6B6B', red: '#C62828', green: '#1B8A3A' };

export function Btn({ title, onPress, kind = 'primary', busy, disabled, style }) {
  const bg = kind === 'primary' ? C.brand : kind === 'danger' ? C.red : C.soft;
  const fg = kind === 'danger' ? '#fff' : C.ink;
  return (
    <TouchableOpacity onPress={onPress} disabled={busy || disabled} style={[s.btn, { backgroundColor: bg, opacity: disabled ? 0.5 : 1 }, style]}>
      {busy ? <ActivityIndicator color={fg} /> : <Text style={[s.btnT, { color: fg }]}>{title}</Text>}
    </TouchableOpacity>
  );
}

export const Card = ({ children, style }) => <View style={[s.card, style]}>{children}</View>;
export const H = ({ children }) => <Text style={s.h}>{children}</Text>;
export const P = ({ children, style }) => <Text style={[s.p, style]}>{children}</Text>;

export const s = StyleSheet.create({
  btn: { paddingVertical: 14, borderRadius: 12, alignItems: 'center', marginTop: 8 },
  btnT: { fontSize: 16, fontWeight: '700' },
  card: { backgroundColor: C.bg, borderRadius: 16, padding: 16, shadowColor: '#000', shadowOpacity: 0.15, shadowRadius: 8, elevation: 6 },
  h: { fontSize: 20, fontWeight: '800', color: C.ink, marginBottom: 6 },
  p: { fontSize: 15, color: C.ink, marginVertical: 2 },
  input: { backgroundColor: C.soft, borderRadius: 10, padding: 12, fontSize: 16, marginVertical: 5 },
  screen: { flex: 1, backgroundColor: C.bg, padding: 24, justifyContent: 'center' },
  sheet: { position: 'absolute', left: 12, right: 12, bottom: 24 },
});
