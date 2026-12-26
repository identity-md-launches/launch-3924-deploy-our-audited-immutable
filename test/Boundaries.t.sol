// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @dev Edges the happy path never reaches: exact length limits, repeated calls, wrong callers,
///      wrong accounts and every action on a tile after exit.
contract BoundariesTest is Fixture {
    uint256 private id;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 1);
    }

    function _collapse(uint256 tokenId, address account, string memory did, string memory pointer) external {
        registry.collapse(tokenId, account, did, pointer);
    }

    /// forge-config: default.fuzz.runs = 512
    function testFuzzDidLengthLimit(uint256 length) public {
        length = bound(length, 8, 140);
        string memory did = string.concat("did:web:", repeat("a", length - 8));
        address account = registry.createAccount(id, 0);
        vm.prank(alice);
        if (length <= 8 || length > 128) vm.expectRevert(PSTRegistry.InvalidDID.selector);
        registry.collapse(id, account, did, EIN);
        if (length > 8 && length <= 128) assertEq(registry.bindingOf(id).atDid, did);
        else assertEq(registry.bindingCount(id), 0);
    }

    /// forge-config: default.fuzz.runs = 512
    function testFuzzPointerLengthLimit(uint256 length) public {
        length = bound(length, 4, 270);
        string memory pointer = string.concat("ein:", repeat("z", length - 4));
        address account = registry.createAccount(id, 0);
        vm.prank(alice);
        if (length <= 4 || length > 256) vm.expectRevert(PSTRegistry.InvalidPointer.selector);
        registry.collapse(id, account, DID, pointer);
        if (length > 4 && length <= 256) assertEq(registry.bindingOf(id).einPointer, pointer);
        else assertEq(registry.bindingCount(id), 0);
    }

    function testExactLimitsAcceptedOneMoreRefused() public {
        address account = registry.createAccount(id, 0);
        string memory did128 = string.concat("did:plc:", repeat("q", 120));
        string memory ein256 = string.concat("ein:", repeat("r", 252));
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.InvalidDID.selector);
        registry.collapse(id, account, string.concat(did128, "q"), ein256);
        vm.expectRevert(PSTRegistry.InvalidPointer.selector);
        registry.collapse(id, account, did128, string.concat(ein256, "r"));
        registry.collapse(id, account, did128, ein256);
        vm.expectRevert(PSTRegistry.InvalidDID.selector);
        registry.updateDID(id, string.concat(did128, "q"));
        vm.expectRevert(PSTRegistry.InvalidPointer.selector);
        registry.updateEinPointer(id, string.concat(ein256, "r"));
        vm.stopPrank();
        assertEq(bytes(registry.bindingOf(id).atDid).length, 128);
        assertEq(bytes(registry.bindingOf(id).einPointer).length, 256);
        assertEq(registry.bindingCount(id), 1);
    }

    function testWrongPrefixesAndIdentifierlessValuesAreRefused() public {
        address account = registry.createAccount(id, 0);
        string[7] memory dids = [
            "did:key:z6Mkabc",
            "DID:plc:abc",
            "did:plc:",
            "did:plc:-.:_",
            "did:plcabc",
            "did:web:a b",
            "did:web:caf\xc3\xa9"
        ];
        for (uint256 i; i < dids.length; ++i) {
            vm.prank(alice);
            vm.expectRevert(PSTRegistry.InvalidDID.selector);
            registry.collapse(id, account, dids[i], EIN);
        }
        string[6] memory pointers = ["ein:", "EIN:abc", "ein:/~@?=&+", "ein:a\"b", "ein:a\\b", "ein:a#b"];
        for (uint256 i; i < pointers.length; ++i) {
            vm.prank(alice);
            vm.expectRevert(PSTRegistry.InvalidPointer.selector);
            registry.collapse(id, account, DID, pointers[i]);
        }
        assertTrue(registry.stateOf(id) == PSTRegistry.Phase.UNBOUND);
        assertEq(registry.transitionCount(id), 1);
    }

    function testCollapseRefusesWrongAccounts() public {
        uint256 other = mintFor(bob, 0);
        address otherAccount = registry.createAccount(other, 0);
        address undeployed = registry.account(id, bytes32(uint256(2)));
        vm.startPrank(alice);
        // The caller itself.
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.collapse(id, alice, DID, EIN);
        // The right address before it has code.
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.collapse(id, undeployed, DID, EIN);
        // Another tile's account.
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.collapse(id, otherAccount, DID, EIN);
        // An ordinary address and the implementation.
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.collapse(id, bob, DID, EIN);
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.collapse(id, address(implementation), DID, EIN);
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 0);
    }

    function testRepeatedAndOutOfOrderCallsAreRefused() public {
        address predicted = registry.account(id, 0);
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateDID(id, WEB);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateEinPointer(id, EIN);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateAccount(id, predicted);
        vm.stopPrank();
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.bindingOf(id);

        PSTAccount wallet = bind(id);
        address again = registry.createAccount(id, 0);
        assertEq(again, address(wallet), "createAccount is idempotent");
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.AlreadyBound.selector);
        registry.collapse(id, address(wallet), WEB, EIN);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateDID(id, DID);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateEinPointer(id, EIN);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateAccount(id, address(wallet));
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 1);
        assertEq(registry.transitionCount(id), 2);
    }

    function testAccountPredictionRejectsOutOfRangeInputs() public {
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.account(0, 0);
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.account(10_001, 0);
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.account(id, bytes32(uint256(8)));
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.account(id, bytes32(type(uint256).max));
        // Prediction works before mint; creation does not.
        registry.account(10_000, bytes32(uint256(7)));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 2));
        registry.createAccount(2, 0);
    }

    function testTransfersIntoProtocolAddressesAreRefused() public {
        address[3] memory targets = [address(registry), address(implementation), registry.ERC6551_REGISTRY()];
        for (uint256 i; i < 3; ++i) {
            vm.prank(alice);
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.transferFrom(alice, targets[i], id);
        }
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        registry.transferFrom(alice, address(0), id);
        assertEq(registry.ownerOf(id), alice);
        assertEq(registry.transitionCount(id), 1);
    }

    function testEverythingAfterExit() public {
        PSTAccount wallet = bind(id);
        vm.deal(address(wallet), 1 ether);
        vm.prank(alice);
        registry.exit(id);

        bytes memory gone = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id);
        address spare = registry.account(id, bytes32(uint256(1)));
        vm.startPrank(alice);
        vm.expectRevert(gone);
        registry.updateDID(id, WEB);
        vm.expectRevert(gone);
        registry.updateAccount(id, spare);
        vm.expectRevert(gone);
        registry.burn(id);
        vm.expectRevert(gone);
        registry.exit(id);
        vm.expectRevert(gone);
        registry.transferFrom(alice, bob, id);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(alice, 1, "", 0);
        vm.stopPrank();
        vm.expectRevert(gone);
        registry.createAccount(id, bytes32(uint256(1)));
        vm.expectRevert(gone);
        registry.tokenURI(id);

        (bool ok,) = address(wallet).call{value: 1}("");
        assertFalse(ok, "a retired account accepts value");
        assertEq(wallet.owner(), address(0));
        assertEq(wallet.isValidSigner(alice, ""), bytes4(0xffffffff));
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.signatureDigest(bytes32(0));

        // History, tile and binding survive and the archive card says so.
        assertTrue(registry.controlUnavailable(id));
        assertEq(registry.tile(id).tileId, id);
        assertEq(registry.bindingOf(id).tbaAccount, address(wallet));
        PSTRegistry.Transition memory last = registry.transitionAt(id, registry.transitionCount(id) - 1);
        assertTrue(last.kind == PSTRegistry.Change.Exit);
        assertEq(last.from, alice);
        assertEq(last.to, address(0));
        string memory card = registry.tileURI(id);
        assertTrue(_contains(card, '"controlUnavailable":true'));
        assertTrue(_contains(card, '"holder_address":null'));
        // The id is never reissued.
        uint256 next = mintFor(alice, 1);
        assertEq(next, id + 1);
        assertEq(registry.totalSupply(), 1);
    }

    function testWithdrawEdges() public {
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
        registry.withdraw();
        uint256 before = TREASURY.balance;
        vm.prank(TREASURY);
        registry.withdraw();
        assertEq(TREASURY.balance - before, FEE);
        vm.prank(TREASURY);
        vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
        registry.withdraw();
        assertEq(address(registry).balance, 0);
        // Plain ETH cannot be pushed into the registry outside a mint.
        (bool ok,) = address(registry).call{value: 1}("");
        assertFalse(ok);
    }

    function testFamilyIsCheckedBeforeTheFeeAndZeroFeeIsRefused() public {
        vm.startPrank(bob);
        vm.expectRevert(PSTRegistry.InvalidFamily.selector);
        registry.mint{value: 0}(6);
        vm.expectRevert(PSTRegistry.InvalidFamily.selector);
        registry.mint{value: FEE}(255);
        vm.expectRevert(PSTRegistry.IncorrectFee.selector);
        registry.mint{value: 0}(0);
        vm.expectRevert(PSTRegistry.IncorrectFee.selector);
        registry.mint{value: FEE * 2}(0);
        vm.stopPrank();
        assertEq(registry.totalMinted(), 1);
    }

    function _contains(string memory haystack, string memory needle) private pure returns (bool) {
        bytes memory h = bytes(haystack);
        bytes memory n = bytes(needle);
        if (n.length > h.length) return false;
        for (uint256 i; i <= h.length - n.length; ++i) {
            bool hit = true;
            for (uint256 j; j < n.length; ++j) {
                if (h[i + j] != n[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) return true;
        }
        return false;
    }
}
