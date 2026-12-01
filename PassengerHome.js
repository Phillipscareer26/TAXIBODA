import React, { useEffect, useState, useCallback, useRef } from 'react';
import { View, Text, Alert, Linking, TouchableOpacity, Modal } from 'react-native';
import MapView, { Marker, Circle, Polygon } from 'react-native-maps';
import * as Location from 'expo-location';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { supabase } from '../supabase';
import { useAuth } from '../auth';
import { roadKm, estimateFare, ugx, inArea, discountFor } from '../geo';
import { Btn, Card, H, P, C, s } from '../ui';

const ACTIVE = ['requested', 'accepted', 'arrived', 'ongoing'];
const LABEL = {
  requested: 'Finding a rider near you…',
  accepted: 'Rider is on the way',
  arrived: 'Your rider has arrived',
  ongoing: 'Trip in progress',
  completed: 'Trip completed',
};

async function addressOf(c) {
  try {
    const [a] = await Location.reverseGeocodeAsync(c);
    return [a?.name, a?.street, a?.district || a?.city].filter(Boolean).join(', ') || 'Selected location';
  } catch { return 'Selected location'; }
}

export default function PassengerHome() {
  const { uid, profile, signOut } = useAuth();
  const [pos, setPos] = useState(null);
  const [pickupText, setPickupText] = useState('Current location');
  const [drop, setDrop] = useState(null);
  const [dropText, setDropText] = useState('');
  const [fareCfg, setFareCfg] = useState(null);
  const [ride, setRide] = useState(null);
  const [party, setParty] = useState(null);
  const [busy, setBusy] = useState(false);
  const [rated, setRated] = useState(null);
  const map = useRef(null);
  const [pay, setPay] = useState('cash');
  const [bal, setBal] = useState(0);
  const [areas, setAreas] = useState([]);
  const [tiers, setTiers] = useState([]);
  const [popupTxt, setPopupTxt] = useState(null);
  const [ds, setDs] = useState(null); // discount_status from the server
  const [locErr, setLocErr] = useState(null);
  const [locTry, setLocTry] = useState(0);
  const [popupSeen, setPopupSeen] = useState(true); // true until we know it wasn't shown today

  useEffect(() => {
    supabase.from('wallets').select('balance,bonus_balance').eq('user_id', uid).maybeSingle()
      .then(({ data }) => setBal(Number(data?.balance || 0) + Number(data?.bonus_balance || 0)));
  }, [uid, ride?.status]);

  // location (retryable)
  useEffect(() => {
    (async () => {
      try {
        setLocErr(null);
        const { status } = await Location.requestForegroundPermissionsAsync();
        if (status !== 'granted') return setLocErr('Please allow location access to request a boda.');
        const l = await Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced });
        const c = { latitude: l.coords.latitude, longitude: l.coords.longitude };
        setPos(c);
        setPickupText(await addressOf(c));
      } catch {
        setLocErr('Could not get your location. Turn on GPS and try again.');
      }
    })();
  }, [locTry]);

  // fares, service areas, discount settings
  useEffect(() => {
    supabase.from('fare_settings').select('*').eq('vehicle', 'boda').lte('starts_at', new Date().toISOString())
      .order('starts_at', { ascending: false }).limit(1).then(({ data }) => setFareCfg(data?.[0] || null));
    supabase.from('service_areas').select('*').eq('active', true).then(({ data }) => setAreas(data || []));
    supabase.from('app_settings').select('key,value').in('key', ['passenger_discount_tiers', 'discount_popup']).then(({ data }) => {
      const m = Object.fromEntries((data || []).map((x) => [x.key, x.value]));
      setTiers(m.passenger_discount_tiers || []);
      setPopupTxt(m.discount_popup && typeof m.discount_popup === 'object' ? m.discount_popup : null);
    });
    // show the popup once per (Kampala) day
    const today = new Date(Date.now() + 3 * 3600 * 1000).toISOString().slice(0, 10);
    AsyncStorage.getItem('tabo-popup-day').then((d) => setPopupSeen(d === today)).catch(() => setPopupSeen(false));
  }, []);

  const refreshDiscount = useCallback(() => {
    supabase.rpc('discount_status').then(({ data }) => setDs(data || null));
  }, []);
  useEffect(() => { refreshDiscount(); }, [refreshDiscount, ride?.status]);

  const closePopup = () => {
    setPopupSeen(true);
    const today = new Date(Date.now() + 3 * 3600 * 1000).toISOString().slice(0, 10);
    AsyncStorage.setItem('tabo-popup-day', today).catch(() => {});
  };

  // active ride + realtime
  const loadRide = useCallback(async () => {
    const { data } = await supabase.from('rides').select('*').eq('passenger_id', uid)
      .order('created_at', { ascending: false }).limit(1);
    const r = data?.[0];
    if (!r) return setRide(null);
    if (ACTIVE.includes(r.status) || (r.status === 'completed' && rated !== r.id)) setRide(r); else setRide(null);
  }, [uid, rated]);

  useEffect(() => {
    loadRide();
    const ch = supabase.channel('my-rides')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'rides', filter: `passenger_id=eq.${uid}` }, loadRide)
      .subscribe();
    return () => { supabase.removeChannel(ch); };
  }, [uid, loadRide]);

  // rider details + live location (polled; providers rows are private under RLS)
  useEffect(() => {
    if (!ride || ride.status === 'requested') return setParty(null);
    let on = true;
    const tick = async () => {
      const { data } = await supabase.rpc('get_ride_party', { p_ride: ride.id });
      if (on) setParty(data);
    };
    tick();
    const t = setInterval(tick, 5000);
    return () => { on = false; clearInterval(t); };
  }, [ride?.id, ride?.status]);

  const km = pos && drop ? roadKm(pos, drop) : null;
  const est = km ? estimateFare(fareCfg, km) : null;
  const disc = est && ds?.eligible ? discountFor(tiers, km, est) : 0;
  const pickupArea = pos ? inArea(areas, pos) : null;
  const areasKnown = areas.length > 0;
  const outside = pos && areasKnown && !pickupArea;

  async function pickDrop(e) {
    const c = e.nativeEvent.coordinate;
    if (areasKnown && !inArea(areas, c)) return Alert.alert('Outside our service area', `TABO currently serves: ${areas.map((a) => a.name).join(', ')}.`);
    setDrop(c); setDropText('Locating…');
    setDropText(await addressOf(c));
  }

  async function request() {
    setBusy(true);
    const { error } = await supabase.rpc('request_ride', {
      p_vehicle: 'boda', p_plat: pos.latitude, p_plng: pos.longitude, p_ptext: pickupText,
      p_dlat: drop.latitude, p_dlng: drop.longitude, p_dtext: dropText, p_pay: pay,
    });
    setBusy(false);
    if (error) Alert.alert('Could not request', error.message); else loadRide();
  }

  async function cancel() {
    const { error } = await supabase.rpc('set_ride_status', { p_ride: ride.id, p_status: 'cancelled' });
    if (error) Alert.alert('Error', error.message);
    setDrop(null); loadRide();
  }

  async function sos() {
    Alert.alert('Send SOS?', 'TABO support will be alerted with your location.', [
      { text: 'Cancel' },
      { text: 'Send SOS', style: 'destructive', onPress: async () => {
        await supabase.from('sos_alerts').insert({ user_id: uid, ride_id: ride.id, lat: pos?.latitude, lng: pos?.longitude });
        Alert.alert('SOS sent', 'Help is being notified.');
      } },
    ]);
  }

  async function rate(stars) {
    await supabase.from('ratings').insert({ ride_id: ride.id, from_user: uid, to_user: ride.provider_id, stars });
    setRated(ride.id); setRide(null); setDrop(null);
  }

  function report() {
    const send = async (reason) => {
      const { error } = await supabase.from('reports').insert({ ride_id: ride.id, reported_user: ride.provider_id, reported_by: uid, reason });
      Alert.alert(error ? 'Could not send' : 'Thanks', error ? error.message : 'Your report was sent to TABO.');
    };
    Alert.alert('Report rider', 'What went wrong?', [
      { text: 'Unsafe riding', onPress: () => send('Unsafe riding') },
      { text: 'Rude behaviour', onPress: () => send('Rude behaviour') },
      { text: 'Overcharged', onPress: () => send('Overcharged') },
    ]);
  }

  if (!pos) {
    return (
      <View style={s.screen}>
        <H>{locErr ? 'Location needed' : 'Getting your location…'}</H>
        {locErr ? <P>{locErr}</P> : null}
        {locErr ? <Btn title="Try again" onPress={() => setLocTry((n) => n + 1)} /> : null}
        {locErr ? <Btn kind="soft" title="Open settings" onPress={() => Linking.openSettings()} /> : null}
      </View>
    );
  }

  const riderPin = party?.lat ? { latitude: party.lat, longitude: party.lng } : null;

  return (
    <View style={{ flex: 1 }}>
      <MapView ref={map} style={{ flex: 1 }} showsUserLocation
        initialRegion={{ ...pos, latitudeDelta: 0.03, longitudeDelta: 0.03 }}
        onPress={!ride ? pickDrop : undefined}>
        {areas.map((a) => a.kind === 'circle'
          ? <Circle key={a.id} center={{ latitude: a.center_lat, longitude: a.center_lng }} radius={Number(a.radius_km) * 1000} strokeColor="rgba(27,138,58,0.7)" fillColor="rgba(27,138,58,0.06)" />
          : <Polygon key={a.id} coordinates={(a.polygon || []).map(([la, ln]) => ({ latitude: la, longitude: ln }))} strokeColor="rgba(27,138,58,0.7)" fillColor="rgba(27,138,58,0.06)" />)}
        {drop && <Marker coordinate={drop} pinColor="red" title="Drop-off" />}
        {ride && <Marker coordinate={{ latitude: ride.drop_lat, longitude: ride.drop_lng }} pinColor="red" />}
        {riderPin && <Marker coordinate={riderPin} pinColor="gold" title="Your rider" />}
      </MapView>

      <TouchableOpacity onPress={signOut} style={{ position: 'absolute', top: 54, right: 16, backgroundColor: '#fff', padding: 10, borderRadius: 20 }}>
        <Text style={{ fontWeight: '700' }}>Sign out</Text>
      </TouchableOpacity>

      <View style={s.sheet}>
        {!ride && (
          <Card>
            <H>Hi {profile?.full_name?.split(' ')[0] || 'there'} 👋</H>
            {outside ? <P style={{ color: C.red, fontWeight: '700' }}>TABO is not in your area yet. We serve: {areas.map((a) => a.name).join(', ')}.</P> : null}
            <P style={{ color: C.mute }}>From: {pickupText}</P>
            <P>{drop ? `To: ${dropText}` : 'Tap the map to set your drop-off'}</P>
            {est != null && (
              <View>
                {disc > 0 && <P style={{ color: C.mute, textDecorationLine: 'line-through' }}>{ugx(est)}</P>}
                <P style={{ fontWeight: '800', fontSize: 18 }}>≈ {ugx(est - disc)}  ·  {km} km</P>
                {disc > 0 && <P style={{ color: C.green, fontWeight: '700' }}>🎉 You save {ugx(disc)}</P>}
              </View>
            )}
            {est != null && (
              <View style={{ flexDirection: 'row', gap: 8, marginTop: 6 }}>
                <Btn style={{ flex: 1 }} kind={pay === 'cash' ? 'primary' : 'soft'} title="Cash" onPress={() => setPay('cash')} />
                <Btn style={{ flex: 1 }} kind={pay === 'wallet' ? 'primary' : 'soft'} title={`Wallet (${ugx(bal)})`} onPress={() => setPay('wallet')} />
              </View>
            )}
            {est != null && ds?.is_new && ds?.enabled && ds?.used_today && <P style={{ color: C.mute }}>Today's bonus ride is used. A new bonus unlocks at midnight.</P>}
            {est != null && <P style={{ color: C.mute }}>{pay === 'wallet' ? 'Fare is held from your wallet and refunded if cancelled.' : 'Pay cash to the rider.'} Final fare is confirmed by TABO.</P>}
            <Btn title="Request Boda" disabled={!drop || outside} busy={busy} onPress={request} />
          </Card>
        )}

        {ride && ride.status !== 'completed' && (
          <Card>
            <H>{LABEL[ride.status]}</H>
            <P>To: {ride.drop_text}</P>
            <P style={{ fontWeight: '800' }}>{ugx(ride.fare - (ride.discount || 0))} {ride.pay === 'wallet' ? 'wallet' : 'cash'} · {ride.distance_km} km</P>
            {party && (
              <View style={{ marginTop: 6 }}>
                <P>🏍 {party.name} · ★ {party.rating}</P>
                <P>Plate: {party.plate}</P>
                {party.phone ? <Btn kind="soft" title={`Call ${party.phone}`} onPress={() => Linking.openURL(`tel:${party.phone}`)} /> : null}
              </View>
            )}
            {ride.status !== 'ongoing' && <Btn kind="soft" title="Cancel ride" onPress={cancel} />}
            {ride.status !== 'requested' && <Btn kind="danger" title="SOS" onPress={sos} />}
          </Card>
        )}

        {ride?.status === 'completed' && (
          <Card>
            <H>You've arrived 🎉</H>
            <P>{ride.pay === 'wallet' ? `${ugx(ride.fare - (ride.discount || 0))} paid from your wallet.` : `Pay ${ugx(ride.fare - (ride.discount || 0))} cash.`} Rate your rider:</P>
            <View style={{ flexDirection: 'row', justifyContent: 'space-around', marginVertical: 8 }}>
              {[1, 2, 3, 4, 5].map((n) => (
                <TouchableOpacity key={n} onPress={() => rate(n)}><Text style={{ fontSize: 34 }}>⭐</Text><Text style={{ textAlign: 'center' }}>{n}</Text></TouchableOpacity>
              ))}
            </View>
            <Btn kind="soft" title="Report a problem" onPress={report} />
            <Btn kind="soft" title="Skip" onPress={() => { setRated(ride.id); setRide(null); setDrop(null); }} />
          </Card>
        )}
      </View>
      <Modal visible={!!ds && !!popupTxt && !ride && !popupSeen} transparent animationType="fade" onRequestClose={closePopup}>
        <View style={{ flex: 1, backgroundColor: 'rgba(0,0,0,0.55)', justifyContent: 'center', padding: 28 }}>
          <View style={{ backgroundColor: '#fff', borderRadius: 20, padding: 26, alignItems: 'center' }}>
            {ds?.is_new && ds?.enabled ? (
              <>
                <Text style={{ fontSize: 44 }}>🎉</Text>
                <Text style={{ fontSize: 25, fontWeight: '900', textAlign: 'center', marginVertical: 8 }}>{popupTxt?.new_title}</Text>
                <P style={{ textAlign: 'center', color: C.mute }}>{popupTxt?.new_body}</P>
                <P style={{ textAlign: 'center', fontWeight: '700' }}>{ds.days_left} bonus day{ds.days_left === 1 ? '' : 's'} left</P>
              </>
            ) : (
              <>
                <Text style={{ fontSize: 44 }}>🏍</Text>
                <Text style={{ fontSize: 28, fontWeight: '900', textAlign: 'center', marginVertical: 8 }}>{popupTxt?.old_title}</Text>
                <P style={{ textAlign: 'center', color: C.mute }}>{popupTxt?.old_body}</P>
              </>
            )}
            <Btn title="Let's ride" onPress={closePopup} style={{ alignSelf: 'stretch' }} />
          </View>
        </View>
      </Modal>
    </View>
  );
}
