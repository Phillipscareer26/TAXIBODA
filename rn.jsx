import React from 'react';
const flat = (st) => Array.isArray(st) ? Object.assign({}, ...st.map(flat)) : (st || {});
const dom = (Tag) => ({ style, children, ...rest }) => {
  const clean = {}; for (const k of ['testID','numberOfLines']) if (rest[k]!==undefined) clean['data-'+k]=String(rest[k]);
  return React.createElement(Tag, { style: { display: 'flex', flexDirection: 'column', ...flat(style) }, ...clean }, children);
};
export const View = dom('div');
export const SafeAreaView = dom('div');
export const KeyboardAvoidingView = dom('div');
export const Text = ({ style, children }) => <span style={flat(style)}>{children}</span>;
export const ActivityIndicator = () => <span>[spinner]</span>;
export const ScrollView = ({ children, style, contentContainerStyle, refreshControl }) => <div style={{ ...flat(style), ...flat(contentContainerStyle) }}>{children}</div>;
export const FlatList = ({ data, renderItem, ListEmptyComponent, keyExtractor }) => (
  <div>{(data || []).length === 0 ? ListEmptyComponent : (data || []).map((item, index) => <div key={keyExtractor ? keyExtractor(item) : index}>{renderItem({ item, index })}</div>)}</div>
);
export const RefreshControl = () => null;
export const TouchableOpacity = ({ onPress, children, disabled, style }) => <button disabled={disabled} onClick={onPress} style={flat(style)}>{children}</button>;
export const TextInput = ({ value, onChangeText, placeholder, style, secureTextEntry }) => (
  <input placeholder={placeholder} value={value ?? ''} type={secureTextEntry ? 'password' : 'text'} onChange={(e) => onChangeText && onChangeText(e.target.value)} style={flat(style)} />
);
export const Switch = ({ value, onValueChange }) => <input type="checkbox" data-switch checked={!!value} onChange={(e) => onValueChange(e.target.checked)} />;
export const Modal = ({ visible, children }) => (visible ? <div data-modal>{children}</div> : null);
export const StyleSheet = { create: (x) => x, flatten: flat };
export const Platform = { OS: 'android', select: (o) => o.android ?? o.default };
export const Alert = { alert: (title, msg, buttons) => { (window.__alerts = window.__alerts || []).push({ title, msg, buttons }); } };
export const Linking = { openURL: (u) => { (window.__links = window.__links || []).push(u); return Promise.resolve(); }, openSettings: () => Promise.resolve() };
export const Share = { share: (o) => { (window.__shares = window.__shares || []).push(o); return Promise.resolve(); } };
export const Image = () => null;
export const StatusBar = () => null;
