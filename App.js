import React from 'react';
import { View, ActivityIndicator, StatusBar } from 'react-native';
import { AuthProvider, useAuth } from './src/auth';
import { APP_ROLE } from './src/supabase';
import AuthScreen from './src/AuthScreen';
import Shell from './src/Shell';
import { Btn, H, P, s } from './src/ui';

function Root() {
  const { session, profile, loading, signOut } = useAuth();
  if (loading) return <View style={s.screen}><ActivityIndicator size="large" /></View>;
  if (!session) return <AuthScreen />;
  if (!profile) return <View style={s.screen}><ActivityIndicator /></View>;

  const blocked = profile.is_blocked || profile.role !== APP_ROLE;
  if (blocked) {
    return (
      <View style={s.screen}>
        <H>{profile.is_blocked ? 'Account blocked' : 'Wrong app'}</H>
        <P>
          {profile.is_blocked
            ? profile.block_reason || 'Contact TABO support.'
            : `This account is a ${profile.role}. Please use the TABO ${profile.role === 'rider' ? 'Rider' : 'Passenger'} app.`}
        </P>
        <Btn kind="soft" title="Sign out" onPress={signOut} />
      </View>
    );
  }
  return <Shell />;
}

export default function App() {
  return (
    <AuthProvider>
      <StatusBar barStyle="dark-content" />
      <Root />
    </AuthProvider>
  );
}
