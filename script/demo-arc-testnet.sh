#!/usr/bin/env bash
# Solidara Payouts on Arc testnet, end to end, with Circle's native USDC.
#
#   1. Deploy the permissioned RWA token and the payouts module; hook them together.
#   2. Verify three holders and issue 600 / 300 / 100 tokens (a 1,000-token property).
#   3. The issuer funds one payout round with a single USDC transfer: 3 USDC of "December rent".
#   4. Alice claims her 1.80 USDC from her own wallet.
#   5. Bob is frozen: his claim is refused on chain, and his 0.90 USDC stays reserved for him.
#   6. The issuer pushes to [bob, carol]: bob is skipped, carol gets her 0.30 USDC.
#
# Env: DEPLOYER_PK (issuer, pays gas in USDC), and ALICE_PK / BOB_PK / CAROL_PK (testnet-only holder keys).
# USDC on Arc is both gas (msg.value, 18 decimals) and an ERC-20 at 0x3600…0000 (6 decimals). This demo only
# moves the ERC-20 side for payouts, and tops each holder up with a little native USDC for gas.
set -euo pipefail
cd "$(dirname "$0")/.."
RPC="${ARC_RPC:-https://rpc.testnet.arc.io}"
USDC=0x3600000000000000000000000000000000000000
EXPLORER=https://explorer.testnet.arc.io
GAS=(--gas-price 40gwei --priority-gas-price 2gwei)   # Arc's minimum base fee is 20 gwei
say() { printf '\n== %s\n' "$*"; }
send() { cast send "${GAS[@]}" --rpc-url "$RPC" --json "$@" | python3 -c "import sys,json;r=json.load(sys.stdin);print(r['transactionHash'], 'status', int(r['status'],16))"; }
usdc() { python3 -c "print(f'{int(\"$1\".split()[0])/1e6:,.2f} USDC')"; }

ISSUER=$(cast wallet address --private-key "$DEPLOYER_PK")
ALICE=$(cast wallet address --private-key "$ALICE_PK"); BOB=$(cast wallet address --private-key "$BOB_PK"); CAROL=$(cast wallet address --private-key "$CAROL_PK")
[ "$(cast chain-id --rpc-url "$RPC")" = 5042002 ] || { echo "not Arc testnet"; exit 1; }

say "1. deploy (issuer $ISSUER)"
TOKEN=$(forge create src/SolidaraRwaToken.sol:SolidaraRwaToken --broadcast "${GAS[@]}" --rpc-url "$RPC" --private-key "$DEPLOYER_PK" \
  --constructor-args "Solidara Harbor Street" "SHS" "$ISSUER" "$ISSUER" | awk '/Deployed to:/{print $3}')
PAYOUTS=$(forge create src/SolidaraPayouts.sol:SolidaraPayouts --broadcast "${GAS[@]}" --rpc-url "$RPC" --private-key "$DEPLOYER_PK" \
  --constructor-args "$TOKEN" "$USDC" "$ISSUER" "$ISSUER" | awk '/Deployed to:/{print $3}')
echo "token   $TOKEN   $EXPLORER/address/$TOKEN"
echo "payouts $PAYOUTS   $EXPLORER/address/$PAYOUTS"
send "$TOKEN" "setPayouts(address)" "$PAYOUTS" --private-key "$DEPLOYER_PK"

say "2. verify and issue: alice 600, bob 300, carol 100"
for h in "$ALICE" "$BOB" "$CAROL"; do send "$TOKEN" "setVerified(address,bool)" "$h" true --private-key "$DEPLOYER_PK"; done
send "$TOKEN" "mint(address,uint256)" "$ALICE" 600ether --private-key "$DEPLOYER_PK"
send "$TOKEN" "mint(address,uint256)" "$BOB" 300ether --private-key "$DEPLOYER_PK"
send "$TOKEN" "mint(address,uint256)" "$CAROL" 100ether --private-key "$DEPLOYER_PK"
for h in "$ALICE" "$BOB"; do send "$h" --value 0.05ether --private-key "$DEPLOYER_PK"; done   # 0.05 USDC of gas each

say "3. issuer funds the round: 3.00 USDC, one transfer"
send "$USDC" "approve(address,uint256)" "$PAYOUTS" 3000000 --private-key "$DEPLOYER_PK"
send "$PAYOUTS" "deposit(uint256,string)" 3000000 "December rent" --private-key "$DEPLOYER_PK"
for n in alice bob carol; do v=${n^^}; a=${!v}; echo "$n can claim $(usdc "$(cast call "$PAYOUTS" 'claimable(address)(uint256)' "$a" --rpc-url "$RPC")")"; done

bal() { cast call "$USDC" 'balanceOf(address)(uint256)' "$1" --rpc-url "$RPC" | awk '{print $1}'; }
got() { python3 -c "print(f'{($2-$1)/1e6:+,.2f} USDC')"; }

say "4. alice claims from her own wallet"
A0=$(bal "$ALICE")
send "$PAYOUTS" "claim()" --private-key "$ALICE_PK"
echo "alice received $(got "$A0" "$(bal "$ALICE")") (her claim; gas is paid in USDC too, a fraction of a cent)"

say "5. bob is frozen: the contract refuses his claim"
send "$TOKEN" "setFrozen(address,bool)" "$BOB" true --private-key "$DEPLOYER_PK"
OUT=$(cast call "$PAYOUTS" "claim()" --from "$BOB" --rpc-url "$RPC" 2>&1 || true)
SEL=$(cast sig "HolderFrozen(address)")
if echo "$OUT" | grep -q "${SEL#0x}"; then echo "claim refused on chain: HolderFrozen($BOB)"; else echo "claim refused: $OUT" | head -2; fi
echo "bob still owed: $(usdc "$(cast call "$PAYOUTS" 'claimable(address)(uint256)' "$BOB" --rpc-url "$RPC")")"

say "6. issuer pushes to [bob, carol]: bob is skipped, carol is paid"
B0=$(bal "$BOB"); C0=$(bal "$CAROL")
send "$PAYOUTS" "push(address[])" "[$BOB,$CAROL]" --private-key "$DEPLOYER_PK"
echo "carol received $(got "$C0" "$(bal "$CAROL")")"
echo "bob received   $(got "$B0" "$(bal "$BOB")") (frozen: skipped; his 0.90 stays reserved for him)"
echo "pool left:      $(usdc "$(cast call "$PAYOUTS" 'pool()(uint256)' --rpc-url "$RPC")")"
printf '\nTOKEN=%s\nPAYOUTS=%s\n' "$TOKEN" "$PAYOUTS" > deployments-arc-testnet.env
echo "saved deployments-arc-testnet.env"
