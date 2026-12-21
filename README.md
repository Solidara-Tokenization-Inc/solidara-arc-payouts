# Solidara Payouts on Arc and Arbitrum (testnet)

**USDC payouts for tokenized real-world assets, on Arc and Arbitrum test networks.** An issuer funds a payout round (rent, interest, dividends) with **one USDC transfer**. Every verified, unfrozen holder can then claim their pro-rata share. A frozen or no-longer-verified wallet can't collect, and what it earned stays reserved for it.

There's no snapshot, no Merkle tree and no loop over holders. The payouts contract sees every balance change through the token's hook, so a round is shared by exactly the wallets holding at that moment.

This is the Arc port of [Solidara Payouts on Stellar](https://github.com/Solidara-Tokenization-Inc/solidara-stellar-payouts), which uses the same accounting.

## Circle on Arc: what this uses

| Circle product | Where | How |
|---|---|---|
| **USDC (ERC-20 interface)** | `src/SolidaraPayouts.sol`: `deposit` (`usdc.safeTransferFrom`), `claim` and `_pay` (`usdc.safeTransfer` / `trySafeTransfer`) | The payout asset. USDC on Arc testnet is `0x3600000000000000000000000000000000000000`, with 6 decimals. |
| **USDC as gas (native, 18 decimals)** | `script/demo-arc-testnet.sh` | Every transaction pays its fee in USDC. The contract never mixes `msg.value` (18 decimals) into its accounting; it only uses the ERC-20 side (6 decimals). |

Planned (grant milestones):
- **Circle Wallets** (passkey smart accounts): `claim()` already works for any `msg.sender`, including a smart account.
- **Paymaster:** holders claim without holding gas.
- **CCTP V2 and Gateway:** issuers fund rounds with USDC from other chains. CCTP V2 works today as a testnet script (Arc to Arbitrum Sepolia, below); planned: built into the issuer flow, plus Gateway.
- **EURC:** euro payouts.

## Live on Arc testnet (chain 5042002)

| What | Address / tx |
|---|---|
| RWA token "Solidara Harbor Street" (SHS), source verified | [0xe04534850F5A562F63D3eFD24D8D1A143420235B](https://explorer.testnet.arc.io/address/0xe04534850F5A562F63D3eFD24D8D1A143420235B) |
| SolidaraPayouts, source verified | [0x545aD19D3fE4D2c83D70367bFAbcBB9b78297670](https://explorer.testnet.arc.io/address/0x545aD19D3fE4D2c83D70367bFAbcBB9b78297670) |
| Round 1 deposit (3.00 USDC) | [0x42d628d239117472ac54e650210b8bd01d36a6ed05585661bee330ca1f2ae15e](https://explorer.testnet.arc.io/tx/0x42d628d239117472ac54e650210b8bd01d36a6ed05585661bee330ca1f2ae15e) |
| Alice claims 1.80 USDC | [0x13d9d988d187c7f03c85ff8d7a0e3d805ed24e9f9a98f03e16e2e90cc70c2f17](https://explorer.testnet.arc.io/tx/0x13d9d988d187c7f03c85ff8d7a0e3d805ed24e9f9a98f03e16e2e90cc70c2f17) |
| Push: Carol 0.30 USDC, frozen Bob skipped | [0xc5001b7dfce3ea1c76328c325196a6d7590f11de92ed466b6695695ff2171e20](https://explorer.testnet.arc.io/tx/0xc5001b7dfce3ea1c76328c325196a6d7590f11de92ed466b6695695ff2171e20) |

Explorer: https://explorer.testnet.arc.io. Running the demo script prints every transaction hash.

## Live on Arbitrum Sepolia (chain 421614)

The same two contracts, unchanged, with Circle's test USDC (`0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d`). The issuer's USDC came from Arc testnet over **CCTP V2**: burned on Arc, minted on Arbitrum.

| What | Address / tx |
|---|---|
| RWA token "Solidara Harbor Street" (SHS), source verified | [0xB99157f61844bDD368f73e2dbab02085C4E51579](https://sepolia.arbiscan.io/address/0xB99157f61844bDD368f73e2dbab02085C4E51579) |
| SolidaraPayouts, source verified | [0xb61FC46dd18855808cc8e8350f140001711DfAdc](https://sepolia.arbiscan.io/address/0xb61FC46dd18855808cc8e8350f140001711DfAdc) |
| CCTP burn on Arc (3.00 USDC) | [0x52a3f2121142dd971647d971df2360c92df12eb74f3e1f53c346b68bb47160d4](https://explorer.testnet.arc.io/tx/0x52a3f2121142dd971647d971df2360c92df12eb74f3e1f53c346b68bb47160d4) |
| CCTP mint on Arbitrum Sepolia | [0x483d861fe938215a1e857148838c16324fff7dc9f00f4e9c1552552126ef291c](https://sepolia.arbiscan.io/tx/0x483d861fe938215a1e857148838c16324fff7dc9f00f4e9c1552552126ef291c) |
| Round 1 deposit (3.00 USDC) | [0xddd3e1fbc5363337b38a57f3641d1d245561364bec7a3dd84c3569ed7125d1b1](https://sepolia.arbiscan.io/tx/0xddd3e1fbc5363337b38a57f3641d1d245561364bec7a3dd84c3569ed7125d1b1) |
| Alice claims 1.80 USDC | [0xed7142da760e7e6882132dabe31a959e8b3335c4a91e731c8284544c645f9542](https://sepolia.arbiscan.io/tx/0xed7142da760e7e6882132dabe31a959e8b3335c4a91e731c8284544c645f9542) |
| Push: Carol 0.30 USDC, frozen Bob skipped | [0xca6cea5760446058065174f0db40473f4e9bdb9eb4a8e802fb54165a148839c9](https://sepolia.arbiscan.io/tx/0xca6cea5760446058065174f0db40473f4e9bdb9eb4a8e802fb54165a148839c9) |

Run it again: `./script/fund-arbitrum-sepolia-cctp.sh`, then `./script/demo-arbitrum-sepolia.sh`, with the same four keys as the Arc demo. The issuer needs test USDC on Arc and a little ETH on Arbitrum Sepolia, where gas is paid in ETH.

## How it works

- **`src/SolidaraRwaToken.sol`:** a minimal permissioned security token in the ERC-3643 spirit.
  - Only verified, unfrozen wallets can hold or move it.
  - An agent mints, burns, freezes, and recovers lost wallets. A frozen wallet's freeze follows its tokens.
  - Before every balance change, the token calls `payouts.onBalanceChange(...)` with the balances as they were.
- **`src/SolidaraPayouts.sol`:**
  - **Accumulator:** a per-share accumulator (`accMag`, scaled 1e30) with a carried remainder, so no USDC is lost to rounding.
  - **Per holder:** each holder has a `debt` and an `owed` amount, settled on every balance change.
  - **Excluded wallets:** wallets such as the issuer's treasury hold tokens but don't share payouts.
  - **`claim()`:** re-checks `isVerified` and `isFrozen` at claim time.
  - **`push(list)`:** lets the issuer pay holders directly. Ineligible holders, and transfers that fail, are skipped, and those holders keep their share.
  - **Recovery:** when a lost wallet is recovered, its unpaid payouts move to the new wallet.
  - **Wiring check:** every money path refuses to run unless the token is wired to this contract.

## Run it

```bash
forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.6.1 --no-git   # or copy lib/ as here
forge test                      # 19 tests, including a 60-step random walk (fuzzed) and a huge-supply fuzz
DEPLOYER_PK=… ALICE_PK=… BOB_PK=… CAROL_PK=… ./script/demo-arc-testnet.sh
```

The demo deploys both contracts on Arc testnet and verifies three holders (600 / 300 / 100 tokens). Then it:
1. funds one 3.00 USDC round;
2. has alice claim 1.80;
3. freezes bob, whose claim is refused on chain with `HolderFrozen` while his 0.90 stays reserved;
4. pushes to bob and carol, which skips bob and pays carol 0.30.

The issuer needs a little testnet USDC for gas and the round: https://faucet.circle.com.

## Security

- **Internal reviews:** one full review of the contracts plus a re-review of the fixes. Its findings are fixed and covered by tests:
  - a missing check that the module is wired to the token;
  - recovery freeze handling;
  - minting to frozen wallets;
  - push transfer handling;
  - an overflow pre-check.
- **Trust model:** the token's `AGENT_ROLE` can recover any wallet, which is inherent to ERC-3643. Use a multisig for `DEFAULT_ADMIN_ROLE`, `AGENT_ROLE` and `MANAGER_ROLE` in production.
- **Status:** this is a testnet build. It hasn't had an external audit (that's part of the grant milestones).

## License

MIT © Solidara Tokenization, Inc.
