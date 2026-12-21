#!/usr/bin/env bash
# Move test USDC from Arc testnet to Arbitrum Sepolia with Circle CCTP V2 (burn on Arc, mint on Arbitrum). TESTNET ONLY.
# Env: DEPLOYER_PK (holds USDC on Arc testnet and a little ETH on Arbitrum Sepolia).
# Arg: amount in USDC units (default 3000000 = 3 USDC).
# If it stops after the burn, nothing is lost: run it again with BURN_TX=<burn hash> to finish the mint without burning again.
set -euo pipefail
AMOUNT="${1:-3000000}"; BURN_TX="${BURN_TX:-}"
ARC="${ARC_RPC:-https://rpc.testnet.arc.io}"; ARB="${ARB_SEPOLIA_RPC:-https://sepolia-rollup.arbitrum.io/rpc}"
ARC_USDC=0x3600000000000000000000000000000000000000
MESSENGER=0x8FE6B999Dc680CcFDD5Bf7EB0974218be2542DAA; TRANSMITTER=0xE737e5cEBEEBa77EFE34D4aa090756590b1CE275
GAS=(--gas-price 40gwei --priority-gas-price 2gwei)
ZERO=0x0000000000000000000000000000000000000000000000000000000000000000
ME=$(cast wallet address --private-key "$DEPLOYER_PK")
[ "$(cast chain-id --rpc-url "$ARC")" = 5042002 ] && [ "$(cast chain-id --rpc-url "$ARB")" = 421614 ] || { echo "wrong network"; exit 1; }
[ "$(cast balance "$ME" --rpc-url "$ARB")" != 0 ] || { echo "$ME needs a little ETH on Arbitrum Sepolia for the mint; nothing was burned"; exit 1; }

if [ -z "$BURN_TX" ]; then
  cast send "${GAS[@]}" --rpc-url "$ARC" --private-key "$DEPLOYER_PK" "$ARC_USDC" "approve(address,uint256)" "$MESSENGER" "$AMOUNT" >/dev/null
  # --async prints the hash as soon as it is sent, so it is never lost if waiting for the receipt fails
  BURN_TX=$(cast send "${GAS[@]}" --rpc-url "$ARC" --private-key "$DEPLOYER_PK" --async "$MESSENGER" \
    "depositForBurn(uint256,uint32,bytes32,address,bytes32,uint256,uint32)" "$AMOUNT" 3 "$(cast to-uint256 "$ME")" "$ARC_USDC" "$ZERO" 0 2000)
  echo "burn sent on Arc: $BURN_TX"
fi

MSG=""; ATT=""
for _ in $(seq 1 60); do
  J=$(curl -fsS --max-time 10 "https://iris-api-sandbox.circle.com/v2/messages/26?transactionHash=$BURN_TX" 2>/dev/null) || J=""
  read -r MSG ATT < <(printf '%s' "$J" | python3 -c "
import json, re, sys
try: m = json.load(sys.stdin)['messages'][0]
except Exception: m = {}
v = [m.get('message') or '', m.get('attestation') or '']
print(*v) if m.get('status') == 'complete' and all(re.fullmatch('0x[0-9a-fA-F]+', x) for x in v) else print()") || true
  [ -n "$ATT" ] && break
  sleep 3
done
if [ -z "$ATT" ]; then
  echo "Circle has not signed the burn yet. Do not burn again. Finish later with: BURN_TX=$BURN_TX $0"; exit 1
fi
cast send --rpc-url "$ARB" --private-key "$DEPLOYER_PK" --json "$TRANSMITTER" "receiveMessage(bytes,bytes)" "$MSG" "$ATT" \
  | python3 -c "import json,sys;r=json.load(sys.stdin);ok=int(r['status'],16)==1;print('minted on Arbitrum Sepolia:' if ok else 'mint FAILED:',r['transactionHash']);sys.exit(not ok)"
