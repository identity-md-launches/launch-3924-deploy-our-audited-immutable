# Additional mainnet PST tests

These tests extend the accepted suite without changing application code, dependencies, or project configuration. They use the existing chain-1 fixture and the published ERC-6551 singleton runtime. All application calls reach the actual PST contracts; no calls or storage responses are mocked. Test actors, recipients, and funding are local fixtures, not deployment parameters.

| File | Additional guarantees |
| --- | --- |
| `CallbackAtomicity.t.sol` | Mint callbacks observe the committed fee, ownership, history, and cycle list. A buyer can bind, mint again, and forward both tiles in one transaction. Rejecting the outer receiver rolls back both mints, CREATE2 deployments, all account-list entries, bindings, transfers, and fees, and allows a clean retry. Transfer or rotation inside an account execution immediately revokes the old caller; a later revert restores control, history, digest, funds, and execution sequence. |
| `AccountFlowInvariants.t.sol` | Independent input/output ledgers cover all eight account slots of two tiles, including predeployment funding, forced donations, ordinary deposits, payable execution, full-balance spending, failed calls, operators, identity changes, transfers, and rotations. Each successful execution increments only its own counter. Treasury credit excludes forced ETH. Every random sequence finishes by selecting all sixteen accounts and withdrawing their entire retained balances. |
| `SerializationProperties.t.sol` | Valid generated DID and pointer strings survive a single JSON parse exactly; identity edits and holder transfers preserve the SVG and tile commitment. SVG base64 is independently decoded and checked against Foundry's encoder. Every suffix byte is tested against literal permitted alphabets. Maximum-length metadata and the archive remain readable after 256 identity edits. |

The existing suite retains the deployment/code-hash, fixed terms, full lifetime supply, royalties, ERC-1271, cycle rejection, permanent exit, and other wallet-gas checks. The new callback suite also uses the supplied `WalletGas` helper for a nested paid mint and for an execution that transfers control.

## Invariant model

The five supplied discovery perspectives led to these concrete extensions:

- **Conservation:** account ETH plus successful outflows equals actual supplied ETH; treasury credit plus withdrawn mint fees remains exactly two mint fees. Forced donations remain separate from liabilities.
- **State transitions:** account selection and current holder independently determine control. Successful calls advance `state`; failed or unauthorized calls leave both funds and counters unchanged. Callback failure rolls back the entire transaction.
- **Round trips:** every live account can be selected again and emptied after arbitrary rotations and transfers. Serialized identifiers round-trip through a JSON parser; the base64 representation round-trips through an independent decoder and encoder.
- **Value extraction and liveness:** reentrant previous controllers and NFT operators cannot spend; unsuccessful payable calls refund the contribution; spending one wei beyond the balance fails. The end-of-sequence drain proves withdrawal liveness rather than merely checking balances.
- **Protocol properties:** all canonical account slots reject controlling NFTs, self-transfer clears token approval and advances the revision, and each metadata update preserves the immutable tile and original binding.

The account campaign uses three funded holders, a separate operator, a recipient, sixteen actual accounts, and eleven explicitly targeted handler actions. Ghosts accumulate supplied values, paid values, successful calls, holders, selected slots, and expected revision increments. A deterministic test exercises each handler branch before relying on random coverage. Inline settings are 256 invariant runs at depth 64; the contract's three invariants share those sequences. The finishing drain is excluded from randomized selectors and runs through `afterInvariant`.

The liveness property concerns live NFTs. It does not claim that balances survive voluntary permanent exit with an available controller; the existing exit tests cover that separate lifecycle. Neither these tests nor the fixture establish mainnet deployment, current external chain state, or treasury key custody.

## Run offline

Dependencies are already vendored. No additional downloads, RPC endpoint, keys, FFI, or environment mutation from Solidity are required. Use the assignment's seed:

```sh
FOUNDRY_FUZZ_SEED=0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e forge build --offline
FOUNDRY_FUZZ_SEED=0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e forge test --offline -vv
```

During the bounded contributor task, build outputs and cache can be kept under `test/scratch/` with `FOUNDRY_OUT=test/scratch/out` and `FOUNDRY_CACHE_PATH=test/scratch/cache`. Scratch files are not part of this deliverable. The forced-ETH helper deliberately uses a same-transaction CREATE/SELFDESTRUCT, which produces a compiler deprecation warning; no application bytecode contains that opcode.
