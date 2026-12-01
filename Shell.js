import React, { useEffect, useState } from 'react';
import { View, TouchableOpacity, Text } from 'react-native';
import { APP_ROLE } from './supabase';
import { registerPush } from './push';
import PassengerHome from './passenger/PassengerHome';
import RiderGate from './rider/RiderGate';
import WalletScreen from './shared/WalletScreen';
import MoreScreen from './shared/MoreScreen';
import { C } from './ui';

const TABS = [['ride', APP_ROLE === 'rider' ? 'Rides' : 'Ride', '🏍'], ['wallet', 'Wallet', '👛'], ['more', 'More', '☰']];

export default function Shell() {
  const [tab, setTab] = useState('ride');
  useEffect(() => { registerPush(); }, []);
  return (
    <View style={{ flex: 1 }}>
      <View style={{ flex: 1 }}>
        {/* ride tab stays mounted so realtime + location keep running while the user checks the wallet */}
        <View style={{ flex: 1, display: tab === 'ride' ? 'flex' : 'none' }}>
          {APP_ROLE === 'rider' ? <RiderGate /> : <PassengerHome />}
        </View>
        {tab === 'wallet' && <WalletScreen />}
        {tab === 'more' && <MoreScreen />}
      </View>
      <View style={{ flexDirection: 'row', backgroundColor: '#fff', borderTopWidth: 1, borderColor: '#e5e5e5', paddingBottom: 18, paddingTop: 8 }}>
        {TABS.map(([k, label, icon]) => (
          <TouchableOpacity key={k} onPress={() => setTab(k)} style={{ flex: 1, alignItems: 'center' }}>
            <Text style={{ fontSize: 20 }}>{icon}</Text>
            <Text style={{ fontSize: 12, fontWeight: tab === k ? '800' : '500', color: tab === k ? C.ink : C.mute }}>{label}</Text>
          </TouchableOpacity>
        ))}
      </View>
    </View>
  );
}
