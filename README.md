# Solidara Payouts on Arc

**USDC payouts for tokenized real-world assets, on Arc.** An issuer funds a payout round (rent, interest, dividends) with **one USDC transfer**. Every verified, unfrozen holder can then claim their pro-rata share. A frozen or no-longer-verified wallet can't collect, and what it earned stays reserved for it.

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
- **CCTP V2 and Gateway:** issuers fund rounds with USDC from other chains.
- **EURC:** euro payouts.

## Live on Arc testnet (chain 5042002)

| What | Address / tx |
|---|---|
| RWA token "Solidara Harbor Street" (SHS) | see `deployments-arc-testnet.env` and the explorer links below |
| SolidaraPayouts | see `deployments-arc-testnet.env` |

Explorer: https://explorer.testnet.arc.io. Running the demo script prints every transaction hash.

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
