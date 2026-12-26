// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {WalletGas} from "./WalletGas.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

/// @dev A smart wallet that buys tiles, accepts ERC-721s and counts what it receives.
contract GasBuyer is IERC721Receiver {
    uint256 public received;

    function buy(PSTRegistry registry, uint8 family) external payable returns (uint256) {
        return registry.mint{value: msg.value}(family);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        ++received;
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract GasSink {
    uint256 public hits;

    function poke(uint256 x) external payable returns (uint256) {
        hits += x;
        return hits;
    }
}

contract OtherCollection is ERC721 {
    constructor(address holder) ERC721("Other", "OTH") {
        _mint(holder, 7);
    }
}

/// @dev ERC-1271 holder for PSTAccount. Spends some gas before answering, as real smart wallets do.
contract WorkingHolder {
    bytes32 public approved;

    function approve(bytes32 digest) external {
        approved = digest;
    }

    function isValidSignature(bytes32 digest, bytes calldata) external view returns (bytes4) {
        return digest == approved ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }
}

/// @dev An ERC-1271 holder whose check reads storage nobody touched before, so running short of gas is
///      a real outcome inside the holder's own call.
contract ColdHolder {
    address private immutable signer;
    mapping(bytes32 => uint256) private policy;

    constructor(address signer_) {
        signer = signer_;
    }

    function isValidSignature(bytes32 digest, bytes calldata proof) external view returns (bytes4) {
        uint256 sum;
        for (uint256 i; i < 25; ++i) {
            sum += policy[keccak256(abi.encode(digest, i))];
        }
        address who = ecrecover(digest, uint8(proof[64]), bytes32(proof[:32]), bytes32(proof[32:64]));
        return who == signer && sum == 0 ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// @dev Every function below catches a failed call (`try`, OpenZeppelin's receiver check) or forwards
///      all remaining gas and branches on the result. Each must do at a wallet's estimated gas
///      exactly what it does with gas to spare.
contract WalletGasChecksTest is Fixture, WalletGas {
    bytes32 private constant MESSAGE = keccak256("wallet gas challenge");
    uint256 private id;
    PSTAccount private wallet;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 2);
        wallet = bind(id);
        vm.deal(address(wallet), 1 ether);
    }

    function testMintFromAnEoaAtWalletGas() public {
        assertSameAtWalletGas(bob, address(registry), FEE, abi.encodeCall(registry.mint, (uint8(3))));
    }

    function testMintToAContractReceiverAtWalletGas() public {
        GasBuyer buyer = new GasBuyer();
        vm.deal(bob, 1 ether);
        assertSameAtWalletGas(bob, address(buyer), FEE, abi.encodeCall(buyer.buy, (registry, uint8(5))));
    }

    function testSafeTransferToAContractReceiverAtWalletGas() public {
        GasBuyer buyer = new GasBuyer();
        assertSameAtWalletGas(
            alice,
            address(registry),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", alice, address(buyer), id)
        );
    }

    function testWithdrawAtWalletGas() public {
        assertSameAtWalletGas(TREASURY, address(registry), abi.encodeCall(registry.withdraw, ()));
    }

    function testCollapseAndRotationAtWalletGas() public {
        uint256 other = mintFor(bob, 0);
        address created = registry.createAccount(other, bytes32(uint256(3)));
        assertSameAtWalletGas(bob, address(registry), abi.encodeCall(registry.collapse, (other, created, DID, EIN)));
        address next = registry.createAccount(id, bytes32(uint256(1)));
        assertSameAtWalletGas(alice, address(registry), abi.encodeCall(registry.updateAccount, (id, next)));
    }

    function testExecuteAtWalletGas() public {
        GasSink sink = new GasSink();
        assertSameAtWalletGas(
            alice,
            address(wallet),
            abi.encodeCall(PSTAccount.execute, (address(sink), 0.1 ether, abi.encodeCall(sink.poke, (5)), 0))
        );
        // A holder moving value out to itself.
        assertSameAtWalletGas(alice, address(wallet), abi.encodeCall(PSTAccount.execute, (alice, 0.2 ether, "", 0)));
    }

    function testFundingTheAccountAtWalletGas() public {
        assertSameAtWalletGas(bob, address(wallet), 0.01 ether, "");
    }

    function testAccountReceivesAnUnrelatedNftAtWalletGas() public {
        OtherCollection other = new OtherCollection(bob);
        assertSameAtWalletGas(
            bob,
            address(other),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", bob, address(wallet), 7)
        );
    }

    function testEoaSignatureCheckAtWalletGas() public {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        bytes memory proof = abi.encodePacked(r, s, v);
        assertEq(wallet.isValidSignature(MESSAGE, proof), bytes4(0x1626ba7e));
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, proof)));
    }

    /// The accepted answer and the refusal must both be the same at the estimated limit.
    function testColdContractHolderAnswersTheSameAtWalletGas() public {
        ColdHolder holder = new ColdHolder(bob);
        vm.prank(alice);
        registry.transferFrom(alice, address(holder), id);
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(BOB_KEY, digest);
        bytes memory good = abi.encodePacked(r, s, v);
        (v, r, s) = vm.sign(ALICE_KEY, digest);
        bytes memory wrong = abi.encodePacked(r, s, v);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, good)));
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, wrong)));
        assertEq(wallet.isValidSignature(MESSAGE, good), bytes4(0x1626ba7e));
        assertEq(wallet.isValidSignature(MESSAGE, wrong), bytes4(0xffffffff));
    }

    /// `control` is read in a `try`: running short there must not come back as "no owner".
    function testOwnerLookupsAtWalletGas() public {
        assertEq(wallet.owner(), alice);
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.owner, ()));
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSigner, (alice, "")));
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.signatureDigest, (MESSAGE)));
    }

    function testContractHolderSignatureCheckAtWalletGas() public {
        WorkingHolder holder = new WorkingHolder();
        vm.prank(alice);
        registry.safeTransferFrom(alice, address(holder), id);
        holder.approve(wallet.signatureDigest(MESSAGE));
        assertEq(wallet.isValidSignature(MESSAGE, "any"), bytes4(0x1626ba7e));
        // The answer forwarded from the holder must not turn into INVALID at the estimated limit.
        assertSameAtWalletGas(bob, address(wallet), abi.encodeCall(PSTAccount.isValidSignature, (MESSAGE, "any")));
        assertSameAtWalletGas(
            address(holder), address(wallet), abi.encodeCall(PSTAccount.execute, (bob, 0.3 ether, "", 0))
        );
    }
}
