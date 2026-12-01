// One codebase, two apps: APP_ROLE=passenger | rider
const role = process.env.APP_ROLE === 'rider' ? 'rider' : 'passenger';
const isRider = role === 'rider';

module.exports = {
  expo: {
    name: isRider ? 'TABO Rider' : 'TABO',
    slug: isRider ? 'tabo-rider' : 'tabo-passenger',
    scheme: isRider ? 'taborider' : 'tabo',
    version: '0.2.0',
    orientation: 'portrait',
    icon: './assets/icon.png',
    splash: { image: './assets/splash.png', resizeMode: 'contain', backgroundColor: '#F5B301' },
    userInterfaceStyle: 'light',
    ios: {
      bundleIdentifier: isRider ? 'com.taxiboda.rider' : 'com.taxiboda.passenger',
      infoPlist: {
        NSLocationWhenInUseUsageDescription: 'TABO uses your location to find rides and riders.',
        NSLocationAlwaysAndWhenInUseUsageDescription: 'TABO Rider shares your location while you are online, even in the background.',
        UIBackgroundModes: isRider ? ['location', 'remote-notification'] : ['remote-notification'],
      },
    },
    android: {
      package: isRider ? 'com.taxiboda.rider' : 'com.taxiboda.passenger',
      adaptiveIcon: { foregroundImage: './assets/adaptive-icon.png', backgroundColor: '#F5B301' },
      permissions: [
        'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'POST_NOTIFICATIONS',
        ...(isRider ? ['ACCESS_BACKGROUND_LOCATION', 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_LOCATION'] : []),
      ],
      config: { googleMaps: { apiKey: process.env.GOOGLE_MAPS_API_KEY || '' } },
    },
    plugins: [
      ['expo-location', {
        locationWhenInUsePermission: 'TABO uses your location to find rides and riders.',
        locationAlwaysAndWhenInUsePermission: 'TABO Rider shares your location while you are online.',
        isAndroidBackgroundLocationEnabled: isRider,
        isAndroidForegroundServiceEnabled: isRider,
      }],
      ['expo-image-picker', { photosPermission: 'Upload your documents' }],
      ['expo-notifications', { icon: './assets/notification-icon.png', color: '#F5B301' }],
    ],
    extra: {
      appRole: role,
      supabaseUrl: process.env.SUPABASE_URL || 'https://qfmphrzvbhcguxefreiz.supabase.co',
      supabaseKey: process.env.SUPABASE_PUBLISHABLE_KEY || 'sb_publishable_ENSENLBnplreg4Y_YlSiQQ_rD2S5cQI', // public by design; RLS protects data
      easProjectId: process.env.EAS_PROJECT_ID, // from `eas init`; needed for push tokens
    },
  },
};
