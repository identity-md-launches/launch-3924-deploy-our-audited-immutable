// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PSTRegistry} from "../src/PSTRegistry.sol";
import {PSTAccount} from "../src/PSTAccount.sol";
import {TokenBound, IERC6551Registry} from "../src/TokenBound.sol";
import {Rehearse} from "../script/Rehearse.s.sol";

abstract contract Fixture is Test {
    uint256 internal constant MAINNET = 1;
    uint256 internal constant SEPOLIA = 11_155_111;
    uint256 internal constant FEE = 0.005 ether;
    address internal constant TREASURY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    string internal constant DID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz";
    string internal constant EIN = "ein:line/aperiodic-01";
    string internal constant WEB = "did:web:einet.example:tiles:25";
    uint256 internal constant ALICE_KEY = uint256(keccak256("PST synthetic unit test holder A"));
    uint256 internal constant BOB_KEY = uint256(keccak256("PST synthetic unit test holder B"));
    address internal alice;
    address internal bob;
    address internal operator;
    PSTRegistry internal registry;
    PSTAccount internal implementation;

    function setUp() public virtual {
        try vm.activeFork() returns (uint256) {
            // On a fork require both the real network and the existing singleton.
            assertEq(block.chainid, MAINNET);
        } catch {
            vm.chainId(MAINNET);
            // Offline only. ERC-6551 public domain deployment bytecode, runtime only.
            // https://eips.ethereum.org/EIPS/eip-6551#registry
            vm.etch(
                TokenBound.REGISTRY,
                hex"608060405234801561001057600080fd5b50600436106100365760003560e01c8063246a00211461003b5780638a54c52f1461006a575b600080fd5b61004e6100493660046101b7565b61007d565b6040516001600160a01b03909116815260200160405180910390f35b61004e6100783660046101b7565b6100e1565b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b60015284601552605560002060601b60601c60005260206000f35b600060806024608c376e5af43d82803e903d91602b57fd5bf3606c5285605d52733d60ad80600a3d3981f3363d3d373d3d3d363d7360495260ff60005360b76055206035523060601b600152846015526055600020803b61018b578560b760556000f580610157576320188a596000526004601cfd5b80606c52508284887f79f19b3655ee38b1ce526556b7731a20c8f218fbda4a3990b6cc4172fdf887226060606ca46020606cf35b8060601b60601c60005260206000f35b80356001600160a01b03811681146101b257600080fd5b919050565b600080600080600060a086880312156101cf57600080fd5b6101d88661019b565b945060208601359350604086013592506101f46060870161019b565b94979396509194608001359291505056fea2646970667358221220ea2fe53af507453c64dd7c1db05549fa47a298dfb825d6d11e1689856135f16764736f6c63430008110033"
            );
        }
        assertEq(TokenBound.REGISTRY.codehash, TokenBound.REGISTRY_HASH);
        alice = vm.addr(ALICE_KEY);
        bob = vm.addr(BOB_KEY);
        operator = makeAddr("operator");
        vm.deal(alice, 60 ether);
        vm.deal(bob, 5 ether);
        (implementation, registry) = new Rehearse().run();
    }

    function mintFor(address buyer, uint8 family) internal returns (uint256) {
        vm.prank(buyer);
        return registry.mint{value: FEE}(family);
    }

    function bind(uint256 id) internal returns (PSTAccount wallet) {
        wallet = PSTAccount(payable(registry.createAccount(id, bytes32(0))));
        vm.prank(registry.ownerOf(id));
        registry.collapse(id, address(wallet), DID, EIN);
    }

    function repeat(bytes1 c, uint256 n) internal pure returns (string memory) {
        bytes memory out = new bytes(n);
        for (uint256 i; i < n; ++i) {
            out[i] = c;
        }
        return string(out);
    }
}
