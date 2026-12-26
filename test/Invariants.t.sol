// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry, PSTAccount} from "./Fixture.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Independent accounting for two users. The handler has no rights on the collection.
contract Handler is Test {
    PSTRegistry private immutable registry;
    address private immutable a;
    address private immutable b;
    uint256 public issued;
    uint256 public exited;
    uint256 public withdrawn;
    mapping(uint256 => address) public holder;
    mapping(uint256 => address) public account;
    mapping(uint256 => uint256) public balance;
    mapping(uint256 => bytes32) public tileHash;
    mapping(uint256 => uint256) public changes;

    constructor(PSTRegistry r, address first, address second) {
        registry = r;
        a = first;
        b = second;
    }

    function buy(uint8 family, bool first) public {
        if (issued == 12) return;
        address buyer = first ? a : b;
        vm.prank(buyer);
        uint256 id = registry.mint{value: 0.005 ether}(family % 6);
        assertEq(id, ++issued);
        holder[id] = buyer;
        tileHash[id] = keccak256(abi.encode(registry.tile(id)));
        changes[id] = 1;
    }

    function transfer(uint256 seed) external {
        uint256 id = seed % issued + 1;
        address from = holder[id];
        if (from == address(0)) return;
        address to = from == a ? b : a;
        vm.prank(from);
        registry.transferFrom(from, to, id);
        holder[id] = to;
        ++changes[id];
    }

    function collapse(uint256 seed, uint8 slot) external {
        uint256 id = seed % issued + 1;
        if (holder[id] == address(0) || account[id] != address(0)) return;
        address predicted = registry.account(id, bytes32(uint256(slot % 8)));
        assertEq(predicted.balance, 0, "balance before CREATE2");
        account[id] = registry.createAccount(id, bytes32(uint256(slot % 8)));
        vm.prank(holder[id]);
        registry.collapse(id, account[id], "did:web:seat.example", "ein:tile");
        ++changes[id];
    }

    function exit(uint256 seed) external {
        uint256 id = seed % issued + 1;
        if (holder[id] == address(0) || balance[id] != 0) return;
        vm.prank(holder[id]);
        registry.burn(id);
        holder[id] = address(0);
        ++exited;
        ++changes[id];
    }

    function pay(uint256 seed, uint96 amount, bool deposit) external {
        uint256 id = seed % issued + 1;
        if (account[id] == address(0) || holder[id] == address(0)) return;
        if (deposit) {
            uint256 value = amount % 0.01 ether;
            vm.prank(holder[id]);
            (bool ok,) = account[id].call{value: value}("");
            require(ok);
            balance[id] += value;
        } else {
            uint256 value = amount % (balance[id] + 1);
            vm.prank(holder[id]);
            PSTAccount(payable(account[id])).execute(holder[id], value, "", 0);
            balance[id] -= value;
        }
    }

    function collect() external {
        address recipient = registry.treasury();
        if (withdrawn == issued * 0.005 ether) return;
        uint256 before = recipient.balance;
        vm.prank(recipient);
        registry.withdraw();
        withdrawn += recipient.balance - before;
    }
}

contract InvariantsTest is Fixture {
    Handler private handler;

    function setUp() public override {
        super.setUp();
        handler = new Handler(registry, alice, bob);
        handler.buy(0, true);
        handler.collapse(0, 1);
        targetContract(address(handler));
        // Use the two funded users as transaction senders. A fork fuzzer can
        // otherwise assign an account itself as the sender and alter its
        // balance outside the handler when the simulated transaction ends.
        targetSender(alice);
        targetSender(bob);
    }

    function invariant_conservationAndPermanentTiles() public view {
        uint256 issued = handler.issued();
        uint256 live = issued - handler.exited();
        assertEq(registry.totalMinted(), issued);
        assertLe(issued, registry.MAX_SUPPLY());
        assertEq(registry.totalSupply(), live);
        assertEq(registry.balanceOf(alice) + registry.balanceOf(bob), live);
        assertEq(registry.pendingWithdrawals(TREASURY), address(registry).balance);
        assertEq(address(registry).balance + handler.withdrawn(), issued * FEE);
        for (uint256 id = 1; id <= issued; ++id) {
            (address owner, address active, uint256 revision) = registry.control(id);
            assertEq(owner, handler.holder(id));
            assertEq(registry.controlUnavailable(id), owner == address(0));
            assertEq(keccak256(abi.encode(registry.tile(id))), handler.tileHash(id));
            assertEq(revision, handler.changes(id));
            address wallet = handler.account(id);
            assertEq(active, owner == address(0) ? address(0) : wallet);
            if (wallet != address(0)) {
                assertEq(wallet.balance, handler.balance(id), "funds in account");
                assertEq(PSTAccount(payable(wallet)).owner(), owner);
                assertTrue(registry.stateOf(id) == PSTRegistry.Phase.BOUND);
            }
        }
    }
}
