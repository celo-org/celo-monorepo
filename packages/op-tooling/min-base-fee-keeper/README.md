# Min base fee keeper

Keeps Celo's base fee floor (`SystemConfig.minBaseFee` on L1, applied from Jovian) at a
USD target: a USDT transfer paid in USDT (115,501 gas) costs `TARGET_USD_PER_TX` at the floor.

It calls `setMinBaseFee` through a Zodiac Roles v2 module on the SystemConfig owner Safe,
which limits the floor to fixed bounds. It reads CELO/USD from Chainlink on Celo Mainnet
and cross-checks it against Coinbase. It sends nothing when the Chainlink price is over an
hour old, the two prices differ by more than 3%, or the change is below 1%.

## Run

Settings come from env: `NETWORK` (`mainnet`, `sepolia` or `chaos`), `L1_RPC_URL`, `ROLES`
and a signing key. `ROLES` defaults to the deployed Roles proxy on Sepolia and Chaos.
Optional overrides and their defaults are in `loadConfig` in `src/keeper.ts`.

The signing key is one of these, and not needed with `DRY_RUN=true`:

- `KEEPER_KMS_KEY_VERSION`: a Cloud KMS key version
  (`projects/<p>/locations/<l>/keyRings/<r>/cryptoKeys/<k>/cryptoKeyVersions/<n>`), used
  through [`@valora/viem-account-hsm-gcp`](https://github.com/valora-xyz/viem-account-hsm-gcp)
  using Application Default Credentials.
- `KEEPER_PRIVATE_KEY`: a raw private key, for testing.

With a key set, every run, dry and skipped ones included, loads the key and logs its
address. So a missing IAM permission or a disabled key fails the next run, not only one
that sends.

```bash
yarn install && yarn build
NETWORK=chaos L1_RPC_URL=<sepolia rpc> node dist/index.js --dry-run
NETWORK=chaos L1_RPC_URL=<sepolia rpc> KEEPER_PRIVATE_KEY=<key> node dist/index.js
# With a KMS key, after `gcloud auth application-default login`:
NETWORK=chaos L1_RPC_URL=<sepolia rpc> KEEPER_KMS_KEY_VERSION=<key version> node dist/index.js
```

The KMS key is a secp256k1 signing key. The function's service account needs
`roles/cloudkms.signerVerifier` on it, which also allows reading the public key. On the
Roles modifier, the Safe must enable the key's address as a module (`enableModule`) and
assign it the role (`assignRoles`). The address also needs ETH for gas.

```bash
gcloud kms keys create <key> --keyring=<ring> --location=<region> \
  --purpose=asymmetric-signing --default-algorithm=ec-sign-secp256k1-sha256 --protection-level=hsm
gcloud kms keys add-iam-policy-binding <key> --keyring=<ring> --location=<region> \
  --member=serviceAccount:<function-service-account> --role=roles/cloudkms.signerVerifier
```

It prints the result as JSON on the last line. It fails (exit code 1 locally, HTTP 500 and
an `ERROR` log entry as a function) when a human should look: stale or disagreeing prices,
a floor the Roles module rejects, or a failed tx.

As a daily Google Cloud Function, signing with a KMS key, with the RPC URL in Secret Manager.
The function's service account also needs `roles/secretmanager.secretAccessor` on the RPC
URL secret, or the deploy fails:

```bash
gcloud secrets add-iam-policy-binding <rpc-secret> \
  --member=serviceAccount:<function-service-account> --role=roles/secretmanager.secretAccessor
gcloud functions deploy min-base-fee-keeper --gen2 --runtime=nodejs22 --region=<region> \
  --source=. --entry-point=keeper --trigger-http --no-allow-unauthenticated --timeout=300s \
  --max-instances=1 --service-account=<function-service-account> \
  --set-env-vars=NETWORK=mainnet,ROLES=<roles>,KEEPER_KMS_KEY_VERSION=<key version> \
  --set-secrets=L1_RPC_URL=<rpc-secret>:latest
gcloud scheduler jobs create http min-base-fee-keeper --location=<region> \
  --schedule='0 12 * * *' --uri=<function-url> --http-method=POST --attempt-deadline=320s \
  --oidc-service-account-email=<invoker-service-account>
```

Alert on `ERROR` entries from the function and on days without a run.

## Test

```bash
yarn test
```
