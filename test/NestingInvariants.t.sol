// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry} from "./Fixture.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Sends tiles into account addresses of any tile, minted or not, and moves them on as whoever
///      holds them. Calls as an account address stand for the strongest case: an account whose
///      controller will do anything. The registry must refuse exactly the accounts it has listed.
contract NestingHandler is Test {
    PSTRegistry private immutable registry;
    address[2] private users;

    uint256 public constant MAX_TILES = 10;
    uint256 public minted;
    uint256 public nested;
    uint256 public refused;
    uint256 public exits;
    uint256 public heldBack;
    mapping(uint256 => address) public holder;
    mapping(uint256 => bool) public exited;

    constructor(PSTRegistry r, address[2] memory users_) {
        registry = r;
        users = users_;
        for (uint256 i; i < 2; ++i) {
            vm.deal(users_[i], 10 ether);
        }
    }

    function mint(uint256 who, uint8 family) external {
        if (minted == MAX_TILES) return;
        address buyer = users[who % 2];
        vm.prank(buyer);
        uint256 id = registry.mint{value: 0.005 ether}(family % 6);
        assertEq(id, ++minted);
        holder[id] = buyer;
    }

    /// @dev `target` ranges past the minted tiles, so some recipients are not listed yet.
    function nest(uint256 seed, uint256 target, uint8 slot) external {
        uint256 id = seed % minted + 1;
        if (exited[id]) return;
        target = bound(target, 1, MAX_TILES);
        address recipient = registry.account(target, bytes32(uint256(slot % 8)));
        address from = holder[id];
        vm.prank(from);
        if (target <= minted) {
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.transferFrom(from, recipient, id);
            ++refused;
            return;
        }
        registry.transferFrom(from, recipient, id);
        holder[id] = recipient;
        ++nested;
    }

    function rescue(uint256 seed, uint256 who) external {
        uint256 id = seed % minted + 1;
        if (exited[id]) return;
        address from = holder[id];
        address to = users[who % 2];
        vm.prank(from);
        registry.transferFrom(from, to, id);
        holder[id] = to;
    }

    /// @dev A tile may exit only while none of its eight accounts holds a live tile.
    function exit(uint256 seed) external {
        uint256 id = seed % minted + 1;
        if (exited[id]) return;
        bool holdsATile;
        for (uint256 other = 1; other <= minted; ++other) {
            if (!exited[other] && registry.tileOfAccount(holder[other]) == id) holdsATile = true;
        }
        vm.prank(holder[id]);
        if (holdsATile) {
            vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
            registry.exit(id);
            ++heldBack;
            return;
        }
        registry.exit(id);
        exited[id] = true;
        ++exits;
    }

    /// @dev An account address may not mint, whether its tile exists or is the very tile being minted.
    function mintAsAccount(uint256 target, uint8 slot) external {
        target = bound(target, 1, minted + 1);
        address buyer = registry.account(target, bytes32(uint256(slot % 8)));
        vm.deal(buyer, 0.005 ether);
        vm.prank(buyer);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.mint{value: 0.005 ether}(0);
        ++refused;
    }
}

contract NestingInvariantsTest is Fixture {
    NestingHandler private handler;

    function setUp() public override {
        super.setUp();
        handler = new NestingHandler(registry, [alice, bob]);
        handler.mint(0, 0);
        targetContract(address(handler));
        targetSender(makeAddr("nesting sender"));
    }

    /// From any tile, following "held by the account of tile n" must end at an ordinary holder or at an
    /// account of a tile nobody has minted. It may never come back round, which would lock every tile on
    /// the way. A walk longer than the number of tiles is a loop. Nor may it pass through a tile that
    /// exited: that account has no controller left, so the tile inside could never move again.
    /// forge-config: default.invariant.runs = 256
    function invariant_noChainOfTilesClosesIntoALoop() public view {
        uint256 minted = handler.minted();
        assertEq(registry.totalMinted(), minted);
        for (uint256 id = 1; id <= minted; ++id) {
            if (handler.exited(id)) {
                assertTrue(registry.controlUnavailable(id));
                continue;
            }
            assertEq(registry.ownerOf(id), handler.holder(id));
            uint256 at = id;
            uint256 steps;
            while (at != 0) {
                assertLe(++steps, minted, "tiles hold each other in a loop");
                assertFalse(handler.exited(at), "a live tile sits in an account that exit disabled");
                at = registry.tileOfAccount(registry.ownerOf(at));
            }
        }
    }

    /// The walk above is only worth something if chains really form: three deep, then unwound.
    function testThreeTileChainFormsAndUnwinds() public {
        address second = registry.account(2, bytes32(uint256(5)));
        address third = registry.account(3, 0);
        vm.prank(alice);
        registry.transferFrom(alice, second, 1);
        assertEq(mintFor(bob, 1), 2);
        vm.prank(bob);
        registry.transferFrom(bob, third, 2);
        assertEq(mintFor(alice, 2), 3);
        assertEq(registry.tileOfAccount(registry.ownerOf(1)), 2);
        assertEq(registry.tileOfAccount(registry.ownerOf(2)), 3);
        assertEq(registry.tileOfAccount(registry.ownerOf(3)), 0);

        // The last tile cannot be sent down the chain to close it.
        for (uint256 target = 1; target <= 3; ++target) {
            address back = registry.account(target, bytes32(uint256(5)));
            vm.prank(alice);
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.transferFrom(alice, back, 3);
        }

        vm.prank(third);
        registry.transferFrom(third, bob, 2);
        vm.prank(second);
        registry.transferFrom(second, alice, 1);
        assertEq(registry.ownerOf(1), alice);
        assertEq(registry.ownerOf(2), bob);
    }
}
