// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry} from "./Fixture.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

contract RejectPayment {
    receive() external payable {
        revert();
    }
}

contract TreasuryCallback {
    uint256 public attempts;

    receive() external payable {
        ++attempts;
        (bool ok,) = msg.sender.call(abi.encodeCall(PSTRegistry.withdraw, ()));
        require(!ok);
    }
}

contract Receiver is IERC721Receiver {
    bool public reject;
    address public forward;
    bytes public data;

    function configure(bool fail, address target) external {
        reject = fail;
        forward = target;
    }

    function buy(PSTRegistry registry) external payable {
        registry.mint{value: msg.value}(0);
    }

    function onERC721Received(address, address, uint256 id, bytes calldata payload) external returns (bytes4) {
        PSTRegistry registry = PSTRegistry(msg.sender);
        require(registry.ownerOf(id) == address(this));
        require(registry.transitionCount(id) != 0);
        data = payload;
        if (forward != address(0)) registry.transferFrom(address(this), forward, id);
        return reject ? bytes4(0) : this.onERC721Received.selector;
    }
}

contract RegistryTest is Fixture {
    function testCollectionTermsInterfacesAndNonexistentToken() public {
        assertEq(registry.name(), "Personal Superposition Token");
        assertEq(registry.symbol(), "PST");
        assertEq(registry.MAX_SUPPLY(), 10_000);
        assertEq(registry.PLACE_VALUE(), 1);
        assertEq(registry.treasury(), TREASURY);
        assertEq(registry.MINT_FEE(), FEE);
        assertEq(registry.ROYALTY_BPS(), 200);
        assertTrue(registry.supportsInterface(0x01ffc9a7));
        assertTrue(registry.supportsInterface(0x80ac58cd));
        assertTrue(registry.supportsInterface(0x5b5e139f));
        assertTrue(registry.supportsInterface(0x2a55205a));
        assertTrue(registry.supportsInterface(0x49064906));
        assertFalse(registry.supportsInterface(0xffffffff));
        vm.expectPartialRevert(IERC721Errors.ERC721NonexistentToken.selector);
        registry.ownerOf(0);
        vm.expectPartialRevert(IERC721Errors.ERC721NonexistentToken.selector);
        registry.tokenURI(1);
        vm.expectPartialRevert(IERC721Errors.ERC721InvalidOwner.selector);
        registry.balanceOf(address(0));
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        new PSTRegistry(address(0));
    }

    function testMintAllFamilies() public {
        bytes32[6] memory hashes;
        for (uint8 f; f < 6; ++f) {
            uint256 id = mintFor(alice, f);
            PSTRegistry.Tile memory piece = registry.tile(id);
            assertEq(id, f + 1);
            assertEq(piece.tileId, id);
            assertEq(piece.layingOrder, id);
            assertEq(piece.tileFamily, f);
            assertTrue(piece.geometryHash != 0);
            for (uint8 j; j < f; ++j) {
                assertNotEq(hashes[j], piece.geometryHash);
            }
            hashes[f] = piece.geometryHash;
            assertEq(registry.ownerOf(id), alice);
            assertTrue(registry.stateOf(id) == PSTRegistry.Phase.UNBOUND);
            assertFalse(registry.controlUnavailable(id));
            assertEq(registry.transitionCount(id), 1);
            assertEq(registry.bindingCount(id), 0);
        }
        assertEq(registry.balanceOf(alice), 6);
        assertEq(registry.totalSupply(), 6);
        assertEq(registry.totalMinted(), 6);
        assertEq(registry.pendingWithdrawals(TREASURY), 6 * FEE);
    }

    function testFuzzInvalidMintPrice(uint96 value) public {
        vm.assume(value != FEE);
        vm.deal(alice, value);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.IncorrectFee.selector);
        registry.mint{value: value}(0);
        assertEq(registry.totalMinted(), 0);
        assertEq(registry.pendingWithdrawals(TREASURY), 0);
    }

    function testFuzzFamilyRange(uint8 f) public {
        if (f > 5) {
            vm.prank(alice);
            vm.expectRevert(PSTRegistry.InvalidFamily.selector);
            registry.mint{value: FEE}(f);
            assertEq(registry.totalMinted(), 0);
        } else {
            assertEq(registry.tile(mintFor(alice, f)).tileFamily, f);
        }
    }

    function testFuzzRoyalty(uint256 price) public view {
        (address payee, uint256 amount) = registry.royaltyInfo(1, price);
        assertEq(payee, TREASURY);
        assertEq(amount, (price / 10_000) * 200 + (price % 10_000) * 200 / 10_000);
    }

    function testPullOnlyFailedPaymentRestoresAndCallbackCannotDoubleSpend() public {
        vm.etch(TREASURY, type(RejectPayment).runtimeCode);
        mintFor(alice, 2);
        mintFor(bob, 3);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
        registry.withdraw();
        vm.prank(TREASURY);
        vm.expectRevert(PSTRegistry.PaymentFailed.selector);
        registry.withdraw();
        assertEq(registry.pendingWithdrawals(TREASURY), 2 * FEE);
        assertEq(address(registry).balance, 2 * FEE);
        vm.etch(TREASURY, type(TreasuryCallback).runtimeCode);
        uint256 before = TREASURY.balance;
        vm.prank(TREASURY);
        registry.withdraw();
        assertEq(TREASURY.balance, before + 2 * FEE);
        assertEq(TreasuryCallback(payable(TREASURY)).attempts(), 1);
        assertEq(address(registry).balance, 0);
        assertEq(registry.pendingWithdrawals(TREASURY), 0);
        vm.prank(TREASURY);
        vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
        registry.withdraw();
    }

    function testApprovalsOperatorsNoTransferTaxAndReceiverRollback() public {
        uint256 id = mintFor(alice, 5);
        vm.prank(bob);
        vm.expectPartialRevert(IERC721Errors.ERC721InsufficientApproval.selector);
        registry.transferFrom(alice, bob, id);
        vm.prank(alice);
        registry.approve(operator, id);
        assertEq(registry.getApproved(id), operator);
        vm.startPrank(operator);
        vm.expectPartialRevert(IERC721Errors.ERC721InvalidReceiver.selector);
        registry.transferFrom(alice, address(0), id);
        vm.expectPartialRevert(IERC721Errors.ERC721IncorrectOwner.selector);
        registry.transferFrom(bob, operator, id);
        vm.expectPartialRevert(IERC721Errors.ERC721InvalidReceiver.selector);
        registry.safeTransferFrom(alice, address(this), id);
        assertEq(registry.transitionCount(id), 1);
        assertEq(registry.getApproved(id), operator);
        registry.transferFrom(alice, bob, id);
        vm.stopPrank();
        assertEq(registry.getApproved(id), address(0));
        vm.prank(bob);
        registry.setApprovalForAll(operator, true);
        assertTrue(registry.isApprovedForAll(bob, operator));
        Receiver receiver = new Receiver();
        receiver.configure(false, alice);
        vm.prank(operator);
        registry.safeTransferFrom(bob, address(receiver), id, hex"cafe");
        assertEq(receiver.data(), hex"cafe");
        assertEq(registry.ownerOf(id), alice);
        assertEq(registry.balanceOf(bob), 0);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.transitionCount(id), 4);
        assertEq(registry.transitionAt(id, 2).actor, operator);
        assertEq(registry.transitionAt(id, 3).actor, address(receiver));
        assertEq(address(registry).balance, FEE);
        assertEq(registry.pendingWithdrawals(TREASURY), FEE);
    }

    function testMintReceiverRejectionRollsBackHistoryAndCredit() public {
        Receiver receiver = new Receiver();
        receiver.configure(true, bob);
        vm.expectPartialRevert(IERC721Errors.ERC721InvalidReceiver.selector);
        receiver.buy{value: FEE}(registry);
        assertEq(registry.transitionCount(1), 0);
        assertEq(registry.pendingWithdrawals(TREASURY), 0);
        assertEq(registry.totalMinted(), 0);
        receiver.configure(false, bob);
        receiver.buy{value: FEE}(registry);
        assertEq(registry.ownerOf(1), bob);
        assertEq(registry.transitionCount(1), 2);
        assertEq(registry.pendingWithdrawals(TREASURY), FEE);
    }
}
