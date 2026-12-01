import React, { useState } from 'react';
import { View, Text, TextInput, Alert, KeyboardAvoidingView, Platform } from 'react-native';
import { supabase, APP_ROLE } from './supabase';
import { Btn, H, P, C, s } from './ui';

export default function AuthScreen() {
  const [mode, setMode] = useState('in');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [busy, setBusy] = useState(false);

  async function submit() {
    setBusy(true);
    try {
      if (mode === 'in') {
        const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
        if (error) throw error;
      } else {
        if (!name.trim() || !phone.trim()) throw new Error('Enter your name and phone number');
        const { data, error } = await supabase.auth.signUp({
          email: email.trim(), password,
          options: { data: { role: APP_ROLE, full_name: name.trim() } },
        });
        if (error) throw error;
        if (data.session) {
          const { error: pe } = await supabase.from('profiles').update({ phone: phone.trim() }).eq('id', data.session.user.id);
          if (pe) Alert.alert('Account created', 'Your phone number could not be saved (' + (/duplicate|unique/i.test(pe.message) ? 'already used by another account' : pe.message) + '). You can add it later.');
        } else {
          Alert.alert('Check your email', 'Confirm your email, then sign in.');
          setMode('in');
        }
      }
    } catch (e) {
      Alert.alert('Oops', e.message);
    }
    setBusy(false);
  }

  return (
    <KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={s.screen}>
      <Text style={{ fontSize: 40, fontWeight: '900', color: C.ink }}>TABO<Text style={{ color: C.brand }}>.</Text></Text>
      <P style={{ color: C.mute, marginBottom: 20 }}>{APP_ROLE === 'rider' ? 'Boda Rider' : 'Passenger'} app</P>
      <H>{mode === 'in' ? 'Sign in' : 'Create account'}</H>
      {mode === 'up' && (
        <>
          <TextInput style={s.input} placeholder="Full name" value={name} onChangeText={setName} />
          <TextInput style={s.input} placeholder="Phone (e.g. 0772123456)" keyboardType="phone-pad" value={phone} onChangeText={setPhone} />
        </>
      )}
      <TextInput style={s.input} placeholder="Email" autoCapitalize="none" keyboardType="email-address" value={email} onChangeText={setEmail} />
      <TextInput style={s.input} placeholder="Password (min 6)" secureTextEntry value={password} onChangeText={setPassword} />
      <Btn title={mode === 'in' ? 'Sign in' : 'Sign up'} onPress={submit} busy={busy} />
      <Btn kind="soft" title={mode === 'in' ? 'New here? Create account' : 'Have an account? Sign in'} onPress={() => setMode(mode === 'in' ? 'up' : 'in')} />
    </KeyboardAvoidingView>
  );
}
