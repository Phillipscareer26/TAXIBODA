import React, { useEffect, useState, useCallback } from 'react';
import { View, TextInput, Alert, ActivityIndicator, ScrollView } from 'react-native';
import * as ImagePicker from 'expo-image-picker';
import { supabase } from '../supabase';
import { useAuth } from '../auth';
import { Btn, H, P, C, s } from '../ui';
import RiderHome from './RiderHome';

const DOCS = [
  ['national_id', 'National ID', true],
  ['licence', 'Riding permit / licence', true],
  ['selfie', 'Selfie holding your ID', true],
  ['permit', 'Vehicle permit (optional)', false],
];

async function upload(uid, key, uri) {
  const bytes = await (await fetch(uri)).arrayBuffer();
  const path = `${uid}/${key}-${Date.now()}.jpg`;
  const { error } = await supabase.storage.from('provider-docs').upload(path, bytes, { contentType: 'image/jpeg' });
  if (error) throw error;
  return path;
}

export default function RiderGate() {
  const { uid, signOut } = useAuth();
  const [prov, setProv] = useState(undefined);
  const [plate, setPlate] = useState('');
  const [files, setFiles] = useState({});
  const [busy, setBusy] = useState(false);
  const [appeal, setAppeal] = useState('');
  const [editing, setEditing] = useState(false);

  const load = useCallback(async () => {
    const { data } = await supabase.from('providers').select('*').eq('id', uid).maybeSingle();
    setProv(data);
  }, [uid]);
  useEffect(() => {
    load();
    const t = setInterval(load, 20000); // pick up approval / suspension / commission changes
    return () => clearInterval(t);
  }, [load]);

  async function pick(key) {
    const r = await ImagePicker.launchImageLibraryAsync({ mediaTypes: ['images'], quality: 0.6 });
    if (!r.canceled) setFiles((f) => ({ ...f, [key]: r.assets[0].uri }));
  }

  async function submit() {
    if (!plate.trim()) return Alert.alert('Enter your number plate');
    for (const [k, , req] of DOCS) if (req && !files[k]) return Alert.alert('Missing document', 'Please add all required photos.');
    setBusy(true);
    try {
      const urls = {};
      for (const [k] of DOCS) if (files[k]) urls[k] = await upload(uid, k, files[k]);
      const { error } = await supabase.rpc('apply_as_rider', {
        p_plate: plate, p_id_url: urls.national_id, p_licence_url: urls.licence, p_selfie_url: urls.selfie, p_permit_url: urls.permit ?? null,
      });
      if (error) throw error;
      setEditing(false); await load();
    } catch (e) { Alert.alert('Upload failed', e.message); }
    setBusy(false);
  }

  if (prov === undefined) return <View style={s.screen}><ActivityIndicator size="large" /></View>;
  if (prov?.status === 'approved') return <RiderHome prov={prov} reload={load} />;

  if (prov && !editing && prov.status !== 'rejected') {
    const suspended = prov.status === 'suspended';
    return (
      <View style={s.screen}>
        <H>{suspended ? 'Account suspended' : 'Application under review'}</H>
        <P>{suspended ? 'Your account was suspended after reports. You may appeal below.' : 'We are verifying your documents. You will be able to go online once approved.'}</P>
        {suspended && (
          <>
            <TextInput style={s.input} placeholder="Explain your side" multiline value={appeal} onChangeText={setAppeal} />
            <Btn title="Submit appeal" onPress={async () => {
              await supabase.from('appeals').insert({ user_id: uid, message: appeal });
              Alert.alert('Appeal sent'); setAppeal('');
            }} />
          </>
        )}
        <Btn kind="soft" title="Refresh status" onPress={load} />
        <Btn kind="soft" title="Sign out" onPress={signOut} />
      </View>
    );
  }

  return (
    <ScrollView contentContainerStyle={[s.screen, { paddingTop: 70 }]}>
      <H>Become a TABO Boda Rider</H>
      {prov?.status === 'rejected' && <P style={{ color: C.red }}>Rejected: {prov.reject_reason || 'please resubmit clear documents'}</P>}
      <TextInput style={s.input} placeholder="Number plate (e.g. UFA 123A)" autoCapitalize="characters" value={plate} onChangeText={setPlate} />
      {DOCS.map(([k, label]) => (
        <Btn key={k} kind="soft" title={`${files[k] ? '✓ ' : ''}${label}`} onPress={() => pick(k)} />
      ))}
      <Btn title="Submit for verification" busy={busy} onPress={submit} />
      <Btn kind="soft" title="Sign out" onPress={signOut} />
    </ScrollView>
  );
}
