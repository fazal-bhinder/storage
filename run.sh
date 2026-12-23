BASE=906d202
npm i -g npm@12 > /dev/null; hash -r; npm -v
npm ci --no-audit --no-fund > /dev/null 2>&1 || npm ci
cp -n .env.sample .env || true
if [ "$SHARD" = 0 ]; then
  npm run lint; echo "LINT OK"; npm run build 2>&1 | grep -v "^$" | tail -30; echo "BUILD OK"
  npx vitest run --config vitest.unit.config.ts src/storage/backend/s3/backup.test.ts src/storage/events/objects/backup-object.test.ts
  echo "=== WITHOUT THE FIX"
  git checkout -q $BASE -- src/storage/backend/s3/backup.ts
  npx vitest run --config vitest.unit.config.ts src/storage/backend/s3/backup.test.ts 2>&1 | grep -E '✓|×|FAIL|Tests|AssertionError' | head -40 || true
else
  # real copy of an object over 5 GB on RustFS, before and after
  df -h / | tail -1
  docker run -d --name fs --network host -e RUSTFS_ACCESS_KEY=supa-storage -e RUSTFS_SECRET_KEY=secret1234 rustfs/rustfs:1.0.0 > /dev/null
  export AWS_ACCESS_KEY_ID=supa-storage AWS_SECRET_ACCESS_KEY=secret1234 AWS_DEFAULT_REGION=us-east-1
  A="aws --endpoint-url http://127.0.0.1:9000 s3api"
  for i in $(seq 30); do $A list-buckets > /dev/null 2>&1 && break; sleep 2; done
  $A create-bucket --bucket backups > /dev/null
  truncate -s 5300M /tmp/big
  aws --endpoint-url http://127.0.0.1:9000 s3 cp /tmp/big s3://backups/src --content-type image/png --cache-control max-age=3600 --metadata author=jane --no-progress
  rm /tmp/big
  cat > /tmp/repro.ts <<'T'
import { S3Client } from '@aws-sdk/client-s3'
import { ObjectBackup } from './src/storage/backend/s3/backup'
const c = new S3Client({ endpoint: 'http://127.0.0.1:9000', region: 'us-east-1', forcePathStyle: true })
new ObjectBackup(c, { sourceBucket: 'backups', sourceKey: 'src', destinationBucket: 'backups', destinationKey: process.argv[2], size: 5300 * 1024 * 1024 })
  .backup().then(() => process.exit(0), (e) => { console.error(e); process.exit(1) })
T
  cp /tmp/repro.ts ./repro.ts
  echo "=== SOURCE"; $A head-object --bucket backups --key src
  npx tsx --env-file=.env repro.ts after; echo "=== WITH THE FIX"; $A head-object --bucket backups --key after
  $A delete-object --bucket backups --key after
  git checkout -q $BASE -- src/storage/backend/s3/backup.ts
  npx tsx --env-file=.env repro.ts before; echo "=== WITHOUT THE FIX"; $A head-object --bucket backups --key before
fi
