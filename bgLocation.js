// Background location for riders. The task is defined at import time (index.js imports this first)
// so it can run headless when the app is minimised.
import * as TaskManager from 'expo-task-manager';
import * as Location from 'expo-location';
import { supabase } from './supabase';

export const TASK = 'tabo-rider-location';

TaskManager.defineTask(TASK, async ({ data, error }) => {
  if (error || !data?.locations?.length) return;
  const l = data.locations[data.locations.length - 1];
  const { data: { session } } = await supabase.auth.getSession();
  if (!session) return;
  await supabase.from('providers')
    .update({ lat: l.coords.latitude, lng: l.coords.longitude, last_seen: new Date().toISOString() })
    .eq('id', session.user.id);
});

export async function startBg() {
  const fg = await Location.requestForegroundPermissionsAsync();
  if (fg.status !== 'granted') return false;
  const bg = await Location.requestBackgroundPermissionsAsync();
  if (bg.status !== 'granted') return false;
  if (await Location.hasStartedLocationUpdatesAsync(TASK)) return true;
  await Location.startLocationUpdatesAsync(TASK, {
    accuracy: Location.Accuracy.High, timeInterval: 7000, distanceInterval: 20,
    showsBackgroundLocationIndicator: true,
    foregroundService: { notificationTitle: 'TABO Rider is online', notificationBody: 'Sharing your location so you can receive rides.' },
  });
  return true;
}

export async function stopBg() {
  try { if (await Location.hasStartedLocationUpdatesAsync(TASK)) await Location.stopLocationUpdatesAsync(TASK); } catch {}
}
