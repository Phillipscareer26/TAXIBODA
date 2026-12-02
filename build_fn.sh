cd /home/claude/test/fn
for f in dpo-create dpo-callback process-payouts send-push; do
  sed "s#npm:@supabase/supabase-js@2#/home/claude/test/fn/fakesb.js#" /home/claude/tabo/supabase/functions/$f/index.ts > $f.ts
  /opt/npm-tools/node_modules/.bin/esbuild $f.ts --bundle --format=esm --platform=node --outfile=$f.mjs --log-level=error --external:node:* --external:/home/claude/test/fn/fakesb.js || echo "BUILD FAIL $f"
done; echo built
