cd /home/claude/test/h
S=/home/claude/test/h/stubs
NODE_PATH=/home/claude/.npm-global/lib/node_modules /opt/npm-tools/node_modules/.bin/esbuild entry.jsx --bundle --outfile=bundle.js --loader:.js=jsx --define:process.env.NODE_ENV=\"development\" --define:__DEV__=true --log-level=error \
 --alias:react-native=$S/rn.jsx --alias:react-native-maps=$S/maps.jsx --alias:expo-constants=$S/constants.js \
 --alias:@react-native-async-storage/async-storage=$S/asyncstorage.js --alias:@supabase/supabase-js=$S/supabase.js \
 --alias:react-native-url-polyfill/auto=$S/empty.js --alias:expo-location=$S/expo.js --alias:expo-image-picker=$S/expo.js \
 --alias:expo-web-browser=$S/expo.js --alias:expo-notifications=$S/expo.js --alias:expo-device=$S/expo.js --alias:expo-task-manager=$S/expo.js && echo BUNDLE_OK
