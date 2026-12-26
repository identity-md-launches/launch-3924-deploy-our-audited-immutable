# Ethereum mainnet release checks

This record covers the build, local simulations and a read-only Ethereum fork. The deployment service still needs to prepare and independently review the manifest, attest the final build, simulate its factory transaction, deploy and verify both addresses. No transaction was signed or broadcast in this work.

## Source and bytecode

The downloaded [commit](https://github.com/identity-md-launches/launch-3916-build-test-independently-review/commit/2a76137807897ae00332a0afd594192c536edde9) was checked by reconstructing its Git tree from the archive and its commit ID from the commit metadata. The tree was `e4896fbd801238374de894a0335bd841ebc8bb31`. The [design document](https://pds.ein.place/drop/launch-20261223/pst-spec.md) had SHA-256 `a0607458ed1f03e0653948b986624c21a52ef2e5eff162f7ca694e31e9497cd8`.

The original source compiled offline with its original settings. The mainnet build matched all 42 files under `src/`, `lib/`, `docs/abi/` and `foundry.toml` byte for byte. Both creation bytecodes, runtime templates and ABIs also matched the original compilation. Neither contract has unresolved library links.

| Contract | Creation bytes before arguments | Initcode with arguments | Runtime bytes |
| --- | ---: | ---: | ---: |
| PSTAccount | 3,548 | 3,548 | 3,520 |
| PSTRegistry | 19,186 | 19,218 | 18,516 |

[Deployment tests](test/Deployment.t.sol) pin the Keccak-256 hashes of the compiler creation code. The registry hash excludes its constructor argument. Its deployed runtime will contain the actual implementation address.

| Contract | Creation code Keccak-256 |
| --- | --- |
| PSTAccount | `0x0d87d3f2982c3acd8781c2d0a88c4fce3cab577d1bd8cf0a448a0ecbf7713e30` |
| PSTRegistry | `0x0b92566b86be48d6a232434ed1e84c602155d611471bab746cb3e64ee9ee7eca` |

## Run results

Foundry 1.9.0, solc 0.8.26, verifier seed `0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e`. The [README](README.md#reproduce-locally) gives the reproduction commands. A clean project copy excluded scratch files, cached output and protected inputs.

| Check | Result |
| --- | --- |
| Pinned source with original Sepolia chain settings, offline | 69 passed |
| Clean mainnet build, format check and suite | 51 files compiled, format passed, 73 tests passed, zero failed or skipped |
| Mainnet settings with `--isolate` offline | 73 passed |
| Mainnet fork at [block 26,717,895](https://etherscan.io/block/26717895) | 73 passed, zero failed or skipped |
| Additional offline `--match-test testFuzz --fuzz-runs 10000` | Six properties at 10,000 cases each and two length properties at their pinned 512 each, all passed |
| Local CREATE2 rehearsal, chain 1 | Both applications deployed in one call, 4,553,511 gas in the script simulation |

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

The targeted gas report covered RegistryTest, LifecycleTest, AccountTest and MetadataTest. Sample maxima included 505,115 for mint, 103,559 for account creation, 632,437 for collapse, 171,361 for transferFrom and 57,921 for withdrawal. These observations depend on the receiver, storage state and calldata. Use fresh estimates for real transactions.

## Review boundaries

Forge lint flagged event ordering and the wallet's caller-selected ETH destination. Only the current controller can use `execute`. It records the sequence and event before the external CALL, and a failed CALL reverts the entire operation. Control queries are static. The registry commits its records and credit before receiver callbacks, and clears the credit before withdrawal. The tests exercise rejected payments, reentrant withdrawals, receiver forwarding and rollback. No lint suppression was added. Slither and Mythril were not run here.

The supported cycle checks cannot protect every undeployed address, arbitrary custodian or third-party wallet policy. A transfer changes control immediately, and exit can strand funds permanently. The immutable treasury has no fallback. Review these limits and the [operating responsibilities](README.md#after-launch) before release. These checks do not replace independent review.
