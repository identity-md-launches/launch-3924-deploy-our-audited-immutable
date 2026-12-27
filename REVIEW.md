# Ethereum mainnet release checks

This record covers the build, local simulations and a read-only Ethereum fork. The deployment service still needs to prepare and independently review the manifest, attest the final build, simulate its factory transaction, deploy and verify both addresses. No transaction was signed or broadcast in this work.

## Source and bytecode

The downloaded [commit](https://github.com/identity-md-launches/launch-3916-build-test-independently-review/commit/2a76137807897ae00332a0afd594192c536edde9) was checked by reconstructing its Git tree from the archive and its commit ID from the commit metadata. The tree was `e4896fbd801238374de894a0335bd841ebc8bb31`. The [design document](https://pds.ein.place/drop/launch-20261223/pst-spec.md) had SHA-256 `a0607458ed1f03e0653948b986624c21a52ef2e5eff162f7ca694e31e9497cd8`.

The original source compiled offline with its original settings. Before the revision below, the mainnet build matched all 42 files under `src/`, `lib/`, `docs/abi/` and `foundry.toml` byte for byte, and both creation bytecodes, runtime templates and ABIs matched the original compilation.

**This build no longer equals the release.** A fresh clone of the commit was compared with this tree: `src/TokenBound.sol`, `src/TileCard.sol`, `foundry.toml` and every file under `lib/` are identical. `src/PSTAccount.sol`, `src/PSTRegistry.sol` and the two ABI files differ by the [revision](#revision-after-independent-review) only. Neither contract has unresolved library links.

| Contract | Creation bytes before arguments | Initcode with arguments | Runtime bytes | Release runtime bytes |
| --- | ---: | ---: | ---: | ---: |
| PSTAccount | 4,176 | 4,176 | 4,148 | 3,520 |
| PSTRegistry | 19,289 | 19,321 | 18,612 | 18,516 |

[Deployment tests](test/Deployment.t.sol) pin the Keccak-256 hashes of this build's compiler creation code. The registry hash excludes its constructor argument. Its deployed runtime will contain the actual implementation address.

| Contract | Creation code Keccak-256, this build | Release `2a76137`, for comparison |
| --- | --- | --- |
| PSTAccount | `0xb32f7f4bfc060680a83109316843e15ac139a16e9384c3e0defe4a5a82f884f0` | `0x0d87d3f2982c3acd8781c2d0a88c4fce3cab577d1bd8cf0a448a0ecbf7713e30` |
| PSTRegistry | `0xb47ad0a0b4500064f66aae4a36e4978b98009e5d0b6d08954e78ccdb750ece6f` | `0x0b92566b86be48d6a232434ed1e84c602155d611471bab746cb3e64ee9ee7eca` |

## Revision after independent review

An independent reviewer reported four findings on the accepted mainnet candidate. Each was reproduced on that tree before anything changed. The Sepolia audit and the earlier results in this record describe the release bytecode, not these three changes. They have this suite and the reviewer's proof behind them and no separate audit. Whether to ship them or the release byte for byte is the requester's decision.

1. **Signature check through a proxy or module holder, fixed.** With an EIP-1167 proxy in front of a wallet that reads 25 cold slots, the reviewer's proof found the lowest non-reverting gas limit answering `0xffffffff` for a valid holder signature. The account kept about 3.1% of the forwarded gas, above the 1/63 the release tested for. `isValidSignature` now reverts `InsufficientGas()` when a failed holder call used more than half of what it was sent. The proof passes. New tests cover a proxy, a module, a module behind a proxy, a sweep of 481 gas limits with cold accounts, and a holder that refuses by reverting, which is still answered `0xffffffff`. The three gas tests fail when the old threshold is put back.
2. **ERC-1155 receipt, fixed.** A transfer of an ERC-1155 token to an active account reverted in the missing receiver hook. Both hooks now follow the ERC-721 hook: selector with a controller, `NoControl()` without. Tests cover single, batch and mint receipt, moving the tokens out after a tile transfer, refusal by the implementation, an unselected account and an exited tile's account, and the estimated gas limit.
3. **Exit with a tile inside the tile's account, fixed.** Reproduced as reported: after `exit(2)` tile 1 stayed owned by tile 2's account with no controller and `controlUnavailable(1) == false`. `burn` and `exit` now revert `AccountHoldsTile()` while any of the eight supported accounts holds a tile. Tests cover all eight salts, deployed or not, the unwind and an unrelated exit. The nesting invariant handler gained an exit action and asserts that no live tile sits in an exited tile's account. Unit, fuzz and invariant tests all fail with the loop removed. Measured exit cost with empty accounts is 171,173 gas at most in the targeted report.
4. **A tile sent to its own account at salt 8 or above, no code change.** Reproduced and unchanged, as the finding itself concludes. The brief's rule covers the bound account, which stays enforced. A CREATE2 address with an arbitrary salt cannot be recognised before it has code. The README now names this case next to the other unrecognisable destinations.

Residual risk kept and documented in the README: a contract holder that catches its own inner failure, or limits the gas of an inner call, and then returns a refusal normally is reported as a refusal. An unbound tile whose account was sent a tile before mint must be collapsed before it can move that tile out and exit.

## Run results

The table records the release build before the revision: Foundry 1.9.0, solc 0.8.26, verifier seed `0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e`. The [README](README.md#reproduce-locally) gives the reproduction commands. A clean project copy excluded scratch files, cached output and protected inputs.

| Check | Result |
| --- | --- |
| Pinned source with original Sepolia chain settings, offline | 69 passed |
| Clean mainnet build, format check and suite | 51 files compiled, format passed, 73 tests passed, zero failed or skipped |
| Mainnet settings with `--isolate` offline | 73 passed |
| Mainnet fork at [block 26,717,895](https://etherscan.io/block/26717895) | 73 passed, zero failed or skipped |
| Additional offline `--match-test testFuzz --fuzz-runs 10000` | Six properties at 10,000 cases each and two length properties at their pinned 512 each, all passed |
| Local CREATE2 rehearsal, chain 1 | Both applications deployed in one call, 4,553,511 gas in the script simulation |

After the revision, with Foundry 1.8.5, solc 0.8.26 and the same seed, offline on chain 1: `forge build`, `forge fmt --check` and `forge test` pass with **83 tests, zero failed or skipped**, and the reviewer's proof passes as an 84th when copied into the tree. The handler counts below are unchanged, still with zero reverts, and the nesting handler now includes exits. The local rehearsal used 4,698,751 gas. The `--isolate` run passed with the same count. The `--match-test testFuzz --fuzz-runs 10000` run passed with seven properties at 10,000 cases each and the two length properties at their pinned 512. The mainnet fork run was not repeated for this build, since no archive endpoint was available here.

In each full mainnet suite, the accounting handler ran 6,144 calls, the nesting handler ran 12,288 and the lifecycle handler ran 6,144 for five shared invariants. **24,576 handler calls, zero handler reverts.** Expected protocol rejections are asserted within those calls. These properties cover fee and wallet balances, live and lifetime supply, historical records, ownership cycles, active control and signatures.

The fork block hash was `0x197f34ca9391cfc4c3800cd978be4933ea0dc39b14aef08865e30505539defa9`. The 571-byte [mainnet singleton](https://etherscan.io/address/0x000000006551c19487814612e58FE06813775758#code) matched the published ERC-6551 program and the collection's code hash. The eight predictions matched the singleton's addresses and account deployments. The treasury had an [EIP-7702 delegation](https://eips.ethereum.org/EIPS/eip-7702) at this block. Simulating a withdrawal from it paid the exact credit. A fork can exercise receipt of ETH but cannot establish key custody or guarantee future wallet behavior.

## Mainnet changes and regression checks

- The rehearsal rejects other chains. Offline fixtures use chain 1 and the published singleton runtime. Fork fixtures require chain 1 and existing code. The negative account and signing tests now exercise Sepolia as the wrong chain. A signature made with the Sepolia domain fails even with the same account, holder, challenge and revision.
- The original synthetic control responses were replaced with actual transfer attempts and a nested account reached by transferring to a later tile's address before mint. The nested wallet validates its own proof, while the inner account rejects it. Transferring the NFT back out restores control.
- On the first fork run, the default test deployment address already held one wei. Treasury payment succeeded and the original empty-balance assertion failed. The suite now uses the CREATE2 rehearsal. A dedicated regression funds the predicted registry address before deployment and verifies that the full opening balance remains uncredited after mint and withdrawal.
- The deployment test checks both CREATE2 predictions, linkage, constructor size and runtime size, and scans reachable application opcodes for CALLCODE, DELEGATECALL and SELFDESTRUCT. It does not predict production salts or addresses. The deployer's actual protected checks require the final factory inputs.

## Gas and rendering

The full-supply test performed 10,000 paid mints with bulk gas metering suspended, then restored metering to check the final tile. It verified 50 ETH credited and no reopening after exit. The largest measured cold `tokenURI` call among six families with maximum-length fields used 190,520 gas. The five-digit word tile at ID 10,000 used **194,184 gas**, including return data. Both tests enforce a strict ceiling below 16,770,000.

A separate local serialization check parsed 112 responses across 28 designs, each unbound, bound, transferred and archived. It rejected duplicate JSON keys, required canonical base64, parsed the XML and checked the serial, label, phase, place value and holder changes. All passed.

The token URI figures above were measured on the release build. The same tests enforce the ceiling on this one. The targeted gas report, repeated on this build with the same maxima, covered RegistryTest, LifecycleTest, AccountTest and MetadataTest. Sample maxima included 505,115 for mint, 103,559 for account creation, 632,437 for collapse, 171,361 for transferFrom and 57,921 for withdrawal. These observations depend on the receiver, storage state and calldata. Use fresh estimates for real transactions.

## Review boundaries

Forge lint flagged event ordering and the wallet's caller-selected ETH destination. Only the current controller can use `execute`. It records the sequence and event before the external CALL, and a failed CALL reverts the entire operation. Control queries are static. The registry commits its records and credit before receiver callbacks, and clears the credit before withdrawal. The tests exercise rejected payments, reentrant withdrawals, receiver forwarding and rollback. No lint suppression was added. Slither and Mythril were not run here.

The supported cycle checks cannot protect every undeployed address, arbitrary custodian or third-party wallet policy. A transfer changes control immediately, and exit can strand funds permanently. The immutable treasury has no fallback. Review these limits and the [operating responsibilities](README.md#after-launch) before release. These checks do not replace independent review.
