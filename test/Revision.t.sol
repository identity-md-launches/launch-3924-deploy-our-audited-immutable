// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {WalletGas} from "./WalletGas.sol";
import {ColdHolder} from "./WalletGasChecks.t.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";

/// @dev A smart wallet that hands the check to a signature module, one call frame further down.
contract ModuleHolder {
    address private immutable module;

    constructor(address module_) {
        module = module_;
    }

    function isValidSignature(bytes32 digest, bytes calldata proof) external view returns (bytes4) {
        return IERC1271(module).isValidSignature(digest, proof);
    }
}

/// @dev A wallet that refuses by reverting, after reading storage nobody touched before.
contract RefusesByRevert {
    mapping(bytes32 => uint256) private policy;

    function isValidSignature(bytes32 digest, bytes calldata) external view returns (bytes4) {
        uint256 sum;
        for (uint256 i; i < 25; ++i) {
            sum += policy[keccak256(abi.encode(digest, i))];
        }
        require(sum != 0, "refused");
        return 0x1626ba7e;
    }
}

interface IReceiver1155 {
    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external returns (bytes4);
    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external
        returns (bytes4);
}

/// @dev The receiver rules of ERC-1155: every transfer and mint to code must be acknowledged.
contract Tokens1155 {
    mapping(address => mapping(uint256 => uint256)) public balanceOf;

    function mint(address to, uint256 id, uint256 amount) external {
        balanceOf[to][id] += amount;
        _acknowledge(address(0), to, id, amount, "");
    }

    function safeTransferFrom(address from, address to, uint256 id, uint256 amount, bytes calldata data) external {
        require(msg.sender == from, "not the holder");
        balanceOf[from][id] -= amount;
        balanceOf[to][id] += amount;
        _acknowledge(from, to, id, amount, data);
    }

    function safeBatchTransferFrom(
        address from,
        address to,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external {
        require(msg.sender == from && ids.length == amounts.length, "not the holder");
        for (uint256 i; i < ids.length; ++i) {
            balanceOf[from][ids[i]] -= amounts[i];
            balanceOf[to][ids[i]] += amounts[i];
        }
        if (to.code.length != 0) {
            require(
                IReceiver1155(to).onERC1155BatchReceived(msg.sender, from, ids, amounts, data) == 0xbc197c81,
                "receiver refused"
            );
        }
    }

    function _acknowledge(address from, address to, uint256 id, uint256 amount, bytes memory data) private {
        if (to.code.length != 0) {
            require(
                IReceiver1155(to).onERC1155Received(msg.sender, from, id, amount, data) == 0xf23a6e61,
                "receiver refused"
            );
        }
    }
}

/// @dev Behaviour added on top of the pinned release after independent review.
contract RevisionTest is Fixture, WalletGas {
    bytes4 private constant VALID = 0x1626ba7e;
    bytes4 private constant INVALID = 0xffffffff;
    bytes32 private constant MESSAGE = keccak256("wallet gas challenge");
    uint256 private id;
    PSTAccount private wallet;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 2);
        wallet = bind(id);
    }

    function signed(uint256 key, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev An EIP-1167 minimal proxy, the way most deployed smart wallets are built.
    function proxyOf(address logic) private returns (address proxy) {
        bytes memory creation = bytes.concat(
            hex"3d602d80600a3d3981f3363d3d373d3d3d363d73", bytes20(logic), hex"5af43d82803e903d91602b57fd5bf3"
        );
        assembly ("memory-safe") {
            proxy := create(0, add(creation, 32), mload(creation))
        }
        assertEq(proxy.code.length, 45);
    }

    function give(address holder) private {
        vm.prank(alice);
        registry.transferFrom(alice, holder, id);
        assertEq(wallet.owner(), holder);
    }

    // ---- ERC-1271 through a holder that runs short of gas below its own frame ----

    function testProxyHolderAnswersTheSameAtWalletGas() public {
        give(proxyOf(address(new ColdHolder(bob))));
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        bytes memory good = signed(BOB_KEY, digest);
        bytes memory wrong = signed(ALICE_KEY, digest);
        assertEq(wallet.isValidSignature(MESSAGE, good), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, wrong), INVALID);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, good)));
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, wrong)));
    }

    function testModuleHolderAnswersTheSameAtWalletGas() public {
        give(address(new ModuleHolder(address(new ColdHolder(bob)))));
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        bytes memory good = signed(BOB_KEY, digest);
        assertEq(wallet.isValidSignature(MESSAGE, good), VALID);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, good)));
        // The same two frames behind a proxy: three frames below the account.
        address module = wallet.owner();
        vm.prank(module);
        registry.transferFrom(module, alice, id);
        give(proxyOf(address(new ModuleHolder(address(new ColdHolder(bob))))));
        good = signed(BOB_KEY, wallet.signatureDigest(MESSAGE));
        assertEq(wallet.isValidSignature(MESSAGE, good), VALID);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, good)));
    }

    /// Every gas limit either reverts or accepts. None turns the holder's valid signature into a refusal.
    function testProxyHolderIsNeverRefusedForLackOfGasAtAnyLimit() public {
        address logic = address(new ColdHolder(bob));
        address holder = proxyOf(logic);
        give(holder);
        uint256 reverted;
        uint256 starved;
        uint256 accepted;
        for (uint256 limit = 20_000; limit <= 140_000; limit += 250) {
            // A fresh challenge and cold accounts on every attempt, as in a transaction of its own.
            bytes32 challenge = keccak256(abi.encode("proxy challenge", limit));
            bytes memory proof = signed(BOB_KEY, wallet.signatureDigest(challenge));
            vm.cool(address(wallet));
            vm.cool(address(registry));
            vm.cool(address(implementation));
            vm.cool(holder);
            vm.cool(logic);
            (bool ok, bytes memory out) =
                address(wallet).staticcall{gas: limit}(abi.encodeCall(wallet.isValidSignature, (challenge, proof)));
            if (!ok) {
                ++reverted;
                if (out.length == 4 && bytes4(out) == PSTAccount.InsufficientGas.selector) ++starved;
                continue;
            }
            assertEq(abi.decode(out, (bytes32)), bytes32(VALID), "valid signature answered invalid at this gas limit");
            ++accepted;
        }
        assertGt(reverted, 0);
        assertGt(starved, 0, "running short below the holder is reported as InsufficientGas");
        assertGt(accepted, 0);
    }

    /// A wallet that refuses by reverting is still a refusal, with gas to spare and at the estimated limit.
    function testHolderRefusingByRevertStaysARefusal() public {
        give(address(new RefusesByRevert()));
        assertEq(wallet.isValidSignature(MESSAGE, "any"), INVALID);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, "any")));
        // Where that revert took most of what was sent, the account does not decide either way.
        uint256 undecided;
        for (uint256 limit = 20_000; limit <= 200_000; limit += 500) {
            bytes32 challenge = keccak256(abi.encode("refusal challenge", limit));
            (bool ok, bytes memory out) =
                address(wallet).staticcall{gas: limit}(abi.encodeCall(wallet.isValidSignature, (challenge, "any")));
            if (ok) assertEq(abi.decode(out, (bytes32)), bytes32(INVALID));
            else if (out.length == 4 && bytes4(out) == PSTAccount.InsufficientGas.selector) ++undecided;
        }
        assertGt(undecided, 0);
    }

    // ---- ERC-1155 receiver hooks ----

    function testActiveAccountReceivesAndMovesERC1155() public {
        Tokens1155 tokens = new Tokens1155();
        assertTrue(wallet.supportsInterface(0x4e2312e0));
        tokens.mint(alice, 7, 5);
        tokens.mint(alice, 8, 2);
        tokens.mint(address(wallet), 9, 1);
        vm.startPrank(alice);
        tokens.safeTransferFrom(alice, address(wallet), 7, 3, "");
        uint256[] memory ids = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        (ids[0], ids[1]) = (7, 8);
        (amounts[0], amounts[1]) = (2, 2);
        tokens.safeBatchTransferFrom(alice, address(wallet), ids, amounts, "note");
        vm.stopPrank();
        assertEq(tokens.balanceOf(address(wallet), 7), 5);
        assertEq(tokens.balanceOf(address(wallet), 8), 2);
        assertEq(tokens.balanceOf(address(wallet), 9), 1);

        // Control follows the tile: only the new holder can move them out.
        vm.prank(alice);
        registry.transferFrom(alice, bob, id);
        bytes memory move = abi.encodeCall(tokens.safeTransferFrom, (address(wallet), bob, 7, 5, ""));
        vm.prank(alice);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(address(tokens), 0, move, 0);
        vm.prank(bob);
        wallet.execute(address(tokens), 0, move, 0);
        assertEq(tokens.balanceOf(bob, 7), 5);
        assertEq(tokens.balanceOf(address(wallet), 7), 0);
    }

    function testAccountsWithoutAControllerRefuseERC1155() public {
        Tokens1155 tokens = new Tokens1155();
        tokens.mint(alice, 7, 5);
        address unselected = registry.createAccount(id, bytes32(uint256(1)));
        uint256[] memory ids = new uint256[](1);
        uint256[] memory one = new uint256[](1);
        (ids[0], one[0]) = (7, 1);
        address[2] memory inert = [address(implementation), unselected];
        vm.startPrank(alice);
        for (uint256 i; i < 2; ++i) {
            vm.expectRevert(PSTAccount.NoControl.selector);
            tokens.safeTransferFrom(alice, inert[i], 7, 1, "");
            vm.expectRevert(PSTAccount.NoControl.selector);
            tokens.safeBatchTransferFrom(alice, inert[i], ids, one, "");
            vm.expectRevert(PSTAccount.NoControl.selector);
            tokens.mint(inert[i], 7, 1);
        }
        // After exit the selected account has no controller either and takes nothing more.
        registry.exit(id);
        vm.expectRevert(PSTAccount.NoControl.selector);
        tokens.safeTransferFrom(alice, address(wallet), 7, 1, "");
        vm.stopPrank();
        assertEq(tokens.balanceOf(alice, 7), 5);
    }

    function testAccountReceivesERC1155AtWalletGas() public {
        Tokens1155 tokens = new Tokens1155();
        tokens.mint(bob, 7, 5);
        assertSameAtWalletGas(
            bob, address(tokens), abi.encodeCall(tokens.safeTransferFrom, (bob, address(wallet), 7, 1, ""))
        );
        uint256[] memory ids = new uint256[](1);
        uint256[] memory one = new uint256[](1);
        (ids[0], one[0]) = (7, 1);
        assertSameAtWalletGas(
            bob, address(tokens), abi.encodeCall(tokens.safeBatchTransferFrom, (bob, address(wallet), ids, one, ""))
        );
    }

    // ---- exit while one of the tile's accounts still holds a tile ----

    /// @dev Tile `id` goes into an account of the next serial before that serial exists.
    function nestInNextTile(uint8 slot) private returns (uint256 outer, PSTAccount outerWallet) {
        outer = registry.totalMinted() + 1;
        address future = registry.account(outer, bytes32(uint256(slot)));
        vm.prank(alice);
        registry.transferFrom(alice, future, id);
        assertEq(mintFor(bob, 1), outer);
        outerWallet = PSTAccount(payable(registry.createAccount(outer, bytes32(uint256(slot)))));
        assertEq(address(outerWallet), future);
        assertEq(registry.ownerOf(id), future);
    }

    function testExitWaitsUntilTheTilesAccountsHoldNoTile() public {
        (uint256 outer, PSTAccount outerWallet) = nestInNextTile(0);
        vm.prank(bob);
        registry.collapse(outer, address(outerWallet), DID, EIN);
        assertEq(outerWallet.owner(), bob);

        vm.startPrank(bob);
        vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
        registry.exit(outer);
        vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
        registry.burn(outer);
        assertEq(registry.ownerOf(outer), bob);
        assertFalse(registry.controlUnavailable(outer));

        // The nested tile leaves through the account, and nothing can be put back in.
        outerWallet.execute(
            address(registry), 0, abi.encodeCall(registry.transferFrom, (address(outerWallet), bob, id)), 0
        );
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(bob, address(outerWallet), id);
        registry.exit(outer);
        vm.stopPrank();

        assertTrue(registry.controlUnavailable(outer));
        assertEq(outerWallet.owner(), address(0));
        // The tile that was nested keeps a live controller and a truthful record.
        assertEq(registry.ownerOf(id), bob);
        assertFalse(registry.controlUnavailable(id));
        assertEq(wallet.owner(), bob);
        vm.prank(bob);
        registry.transferFrom(bob, alice, id);
        assertEq(registry.ownerOf(id), alice);
    }

    /// The check covers all eight supported accounts, selected or not, deployed or not.
    function testFuzzExitChecksEverySupportedAccount(uint8 slot, bool deploy) public {
        slot = uint8(bound(slot, 0, 7));
        uint256 outer = registry.totalMinted() + 1;
        address future = registry.account(outer, bytes32(uint256(slot)));
        vm.prank(alice);
        registry.transferFrom(alice, future, id);
        assertEq(mintFor(bob, 1), outer);
        if (deploy) registry.createAccount(outer, bytes32(uint256(slot)));

        vm.startPrank(bob);
        vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
        registry.exit(outer);
        // Selecting that account is what lets the holder empty it.
        PSTAccount outerWallet = PSTAccount(payable(registry.createAccount(outer, bytes32(uint256(slot)))));
        registry.collapse(outer, address(outerWallet), DID, EIN);
        outerWallet.execute(
            address(registry), 0, abi.encodeCall(registry.transferFrom, (address(outerWallet), bob, id)), 0
        );
        registry.exit(outer);
        vm.stopPrank();
        assertTrue(registry.controlUnavailable(outer));
        assertEq(registry.ownerOf(id), bob);
        assertEq(registry.totalSupply(), 1);
    }

    function testExitWithEmptyAccountsIsUnchanged() public {
        // A tile nested in another tile's account does not hold back an unrelated exit.
        uint256 other = mintFor(alice, 4);
        (uint256 outer,) = nestInNextTile(3);
        assertSameAtWalletGas(alice, address(registry), abi.encodeCall(registry.exit, (other)));
        vm.prank(alice);
        registry.exit(other);
        assertTrue(registry.controlUnavailable(other));
        assertFalse(registry.controlUnavailable(outer));
        assertEq(registry.totalSupply(), 2);
    }
}
