import React, { useEffect, useState, useCallback, useRef } from 'react';
import { View, Text, Alert, Linking, FlatList, Switch } from 'react-native';
import MapView, { Marker } from 'react-native-maps';
import * as Location from 'expo-location';
import { supabase } from '../supabase';
import { useAuth } from '../auth';
import { haversineKm, ugx } from '../geo';
import { startBg, stopBg } from '../bgLocation';
import { Btn, Card, H, P, C, s } from '../ui';

const NEXT = { accepted: ['arrived', "I've arrived"], arrived: ['ongoing', 'Start trip'], ongoing: ['completed', 'Complete trip'] };

export default function RiderHome({ prov, reload }) {
  const { uid, profile, signOut } = useAuth();
  const [online, setOnline] = useState(!!prov.online);
  const [pos, setPos] = useState(null);
  const [offers, setOffers] = useState([]);
  const [trip, setTrip] = useState(null);
  const [party, setParty] = useState(null);
  const [limits, setLimits] = useState(null);
  const watch = useRef(null);

  useEffect(() => {
    supabase.from('app_settings').select('value').eq('key', 'commission_limit').maybeSingle()
      .then(({ data }) => setLimits(data?.value?.boda));
  }, []);

  const refresh = useCallback(async () => {
    const [{ data: active }, { data: open }] = await Promise.all([
      supabase.from('rides').select('*').eq('provider_id', uid).in('status', ['accepted', 'arrived', 'ongoing']).limit(1),
      supabase.from('rides').select('*').eq('status', 'requested').eq('vehicle', 'boda').order('created_at', { ascending: false }).limit(20),
    ]);
    setTrip(active?.[0] || null);
    setOffers(open || []);
  }, [uid]);

  // realtime ride feed (RLS only lets approved+online riders see open requests of their vehicle type)
  useEffect(() => {
    refresh();
    const ch = supabase.channel('rider-feed')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'rides' }, refresh)
      .subscribe();
    const poll = setInterval(refresh, 15000);
    return () => { supabase.removeChannel(ch); clearInterval(poll); };
  }, [refresh, online]);

  // location sharing while online (foreground)
  useEffect(() => {
    if (!online) { watch.current?.remove(); watch.current = null; stopBg(); return; }
    (async () => {
      const { status } = await Location.requestForegroundPermissionsAsync();
      if (status !== 'granted') { Alert.alert('Location needed to go online'); return setOnline(false); }
      const bgOk = await startBg();
      if (!bgOk) Alert.alert('Allow "Always" location', 'Without it, riders stop being visible when the app is minimised. Enable it in Settings.');
      watch.current = await Location.watchPositionAsync(
        { accuracy: Location.Accuracy.High, timeInterval: 5000, distanceInterval: 15 },
        async (l) => {
          const c = { latitude: l.coords.latitude, longitude: l.coords.longitude };
          setPos(c);
          await supabase.from('providers').update({ lat: c.latitude, lng: c.longitude, last_seen: new Date().toISOString() }).eq('id', uid);
        });
    })();
    return () => { watch.current?.remove(); watch.current = null; };
  }, [online, uid]);

  useEffect(() => {
    if (!trip) return setParty(null);
    supabase.rpc('get_ride_party', { p_ride: trip.id }).then(({ data }) => setParty(data));
  }, [trip?.id]);

  async function toggle(v) {
    const { error } = await supabase.from('providers').update({ online: v }).eq('id', uid);
    if (error) return Alert.alert('Error', error.message);
    await reload?.();
    const { data } = await supabase.from('providers').select('online,commission_owed').eq('id', uid).single();
    setOnline(!!data.online);
    if (v && !data.online) Alert.alert('Cannot go online', 'Your commission balance has reached the limit. Please pay commission first.');
  }

  async function accept(r) {
    const { error } = await supabase.rpc('accept_ride', { p_ride: r.id });
    if (error) Alert.alert('Not available', error.message);
    refresh();
  }

  async function advance(status) {
    const { error } = await supabase.rpc('set_ride_status', { p_ride: trip.id, p_status: status });
    if (error) Alert.alert('Error', error.message);
    if (status === 'completed') {
      if (trip.pay === 'wallet') Alert.alert('Trip complete', `${ugx(trip.fare)} (less commission) was added to your wallet.`);
      else {
        const d = Number(trip.discount || 0);
        Alert.alert('Collect cash', `Collect ${ugx(trip.fare - d)} from the passenger.` + (d > 0 ? ` TABO adds ${ugx(d)} (the passenger discount) to your wallet.` : ''));
      }
    }
    refresh();
  }

  const nav = (lat, lng) => Linking.openURL(`https://www.google.com/maps/dir/?api=1&destination=${lat},${lng}&travelmode=driving`);
  const owed = Number(prov.commission_owed || 0);
  const warn = limits && owed >= limits.warn;

  return (
    <View style={{ flex: 1, backgroundColor: C.soft }}>
      <View style={{ padding: 20, paddingTop: 60, backgroundColor: '#fff' }}>
        <View style={{ flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center' }}>
          <View>
            <H>{online ? "You're online" : "You're offline"}</H>
            <P style={{ color: C.mute }}>{profile?.full_name} · ★ {prov.rating_avg} · {prov.plate}</P>
          </View>
          <Switch value={online} onValueChange={toggle} trackColor={{ true: C.brand }} />
        </View>
        <P style={{ color: warn ? C.red : C.mute }}>
          Commission owed: {ugx(owed)}{limits ? ` / ${ugx(limits.stop)}` : ''}{warn ? ' — pay soon to keep working' : ''}
        </P>
      </View>

      {trip ? (
        <View style={{ flex: 1 }}>
          <MapView style={{ flex: 1 }} showsUserLocation
            region={{ latitude: trip.pickup_lat, longitude: trip.pickup_lng, latitudeDelta: 0.03, longitudeDelta: 0.03 }}>
            <Marker coordinate={{ latitude: trip.pickup_lat, longitude: trip.pickup_lng }} title="Pickup" pinColor="green" />
            <Marker coordinate={{ latitude: trip.drop_lat, longitude: trip.drop_lng }} title="Drop-off" pinColor="red" />
          </MapView>
          <View style={s.sheet}>
            <Card>
              <H>{trip.status === 'ongoing' ? 'Heading to drop-off' : 'Go to pickup'}</H>
              <P>{trip.status === 'ongoing' ? trip.drop_text : trip.pickup_text}</P>
              <P style={{ fontWeight: '800' }}>{ugx(trip.fare)} {trip.pay === 'wallet' ? '(paid via wallet)' : 'fare'} · {trip.distance_km} km</P>
              {trip.pay !== 'wallet' && <P>Collect cash: {ugx(trip.fare - Number(trip.discount || 0))}{Number(trip.discount) > 0 ? `  (+${ugx(trip.discount)} from TABO to your wallet)` : ''}</P>}
              {party && <P>👤 {party.name}</P>}
              {party?.phone ? <Btn kind="soft" title={`Call ${party.phone}`} onPress={() => Linking.openURL(`tel:${party.phone}`)} /> : null}
              <Btn kind="soft" title="Navigate" onPress={() => trip.status === 'ongoing' ? nav(trip.drop_lat, trip.drop_lng) : nav(trip.pickup_lat, trip.pickup_lng)} />
              <Btn title={NEXT[trip.status][1]} onPress={() => advance(NEXT[trip.status][0])} />
              {trip.status !== 'ongoing' && <Btn kind="danger" title="Cancel trip" onPress={() => advance('cancelled')} />}
            </Card>
          </View>
        </View>
      ) : (
        <FlatList
          style={{ flex: 1 }} contentContainerStyle={{ padding: 16 }}
          data={online ? offers : []}
          keyExtractor={(r) => r.id}
          ListEmptyComponent={<P style={{ textAlign: 'center', marginTop: 40, color: C.mute }}>{online ? 'Waiting for ride requests…' : 'Go online to receive requests'}</P>}
          renderItem={({ item: r }) => {
            const away = pos ? haversineKm(pos, { latitude: r.pickup_lat, longitude: r.pickup_lng }).toFixed(1) : null;
            return (
              <Card style={{ marginBottom: 12 }}>
                <P style={{ fontWeight: '800', fontSize: 18 }}>{ugx(r.fare)} · {r.distance_km} km · {r.pay === 'wallet' ? 'prepaid' : 'cash'}</P>
                {r.pay !== 'wallet' && Number(r.discount) > 0 && <P style={{ color: C.mute }}>Collect {ugx(r.fare - Number(r.discount))} + {ugx(r.discount)} from TABO</P>}
                {away && <P style={{ color: C.mute }}>{away} km to pickup</P>}
                <P>📍 {r.pickup_text}</P>
                <P>🏁 {r.drop_text}</P>
                <Btn title="Accept" onPress={() => accept(r)} />
              </Card>
            );
          }}
        />
      )}
      {!trip && <View style={{ padding: 16 }}><Btn kind="soft" title="Sign out" onPress={signOut} /></View>}
    </View>
  );
}
