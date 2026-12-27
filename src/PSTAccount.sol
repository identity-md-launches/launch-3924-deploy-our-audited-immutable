// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IPSTControl, TokenBound} from "./TokenBound.sol";

/// @notice Fixed ERC-6551 implementation for PSTRegistry. Only a currently
/// selected account has authority. The implementation itself stays inert.
contract PSTAccount is IERC1271, IERC721Receiver {
    error NoControl();
    error UnsupportedOperation();
    error InvalidTarget();
    error InsufficientGas();

    event Executed(uint256 indexed sequence, address indexed controller, address indexed to, uint256 value);

    bytes4 private constant INVALID = 0xffffffff;
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant MESSAGE_TYPEHASH = keccak256("PSTMessage(bytes32 hash,uint256 revision)");

    uint256 public state;

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == 0x6faff5f1 || interfaceId == 0x51945447
            || interfaceId == type(IERC1271).interfaceId || interfaceId == type(IERC721Receiver).interfaceId
            || interfaceId == 0x4e2312e0;
    }

    function token() public view returns (uint256 chainId, address tokenContract, uint256 tokenId) {
        return TokenBound.token();
    }

    function _control() private view returns (address, uint256) {
        (uint256 chain, address collection, uint256 id) = token();
        if (chain != block.chainid || collection.code.length == 0) return (address(0), 0);
        try IPSTControl(collection).control(id) returns (address holder, address active, uint256 revision) {
            if (holder != address(this) && active == address(this) && !TokenBound.isAccount(holder)) {
                return (holder, revision);
            }
        } catch {}
        return (address(0), 0);
    }

    function owner() public view returns (address) {
        (address holder,) = _control();
        return holder;
    }

    function isValidSigner(address signer, bytes calldata) external view returns (bytes4) {
        return signer != address(0) && signer == owner() ? this.isValidSigner.selector : INVALID;
    }

    /// @notice Sign this EIP-712 digest, then pass the original hash to isValidSignature.
    /// A transfer away and back must not reactivate an earlier authorization.
    function signatureDigest(bytes32 hash) external view returns (bytes32) {
        (address holder, uint256 revision) = _control();
        if (holder == address(0)) revert NoControl();
        return _digest(hash, revision);
    }

    function _digest(bytes32 hash, uint256 revision) private view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256("PSTAccount"), keccak256("1"), block.chainid, address(this))
        );
        bytes32 message = keccak256(abi.encode(MESSAGE_TYPEHASH, hash, revision));
        return keccak256(abi.encodePacked(hex"1901", domain, message));
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (address holder, uint256 revision) = _control();
        if (holder == address(0)) return INVALID;
        bytes32 digest = _digest(hash, revision);
        // The holder's own key is tried first. An EOA with an EIP-7702 delegation has code and still
        // signs with its key. A contract has no key, so this branch can never accept for one.
        if (signature.length == 65) {
            (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, signature);
            if (err == ECDSA.RecoverError.NoError && signer == holder) return IERC1271.isValidSignature.selector;
        }
        if (holder.code.length != 0) {
            // Copy at most a single ABI word from an untrusted wallet, including on revert.
            bytes memory data = abi.encodeCall(IERC1271.isValidSignature, (digest, signature));
            bool ok;
            bool starved;
            bytes32 result;
            assembly ("memory-safe") {
                let sent := gas()
                ok := staticcall(gas(), holder, add(data, 32), mload(data), 0, 32)
                // A failed call that used more than half of the gas may have run out of it, here or in a
                // frame below the holder (a proxy, a module), and decided nothing. A wallet that refuses
                // by reverting is answered INVALID once the caller sends twice what that revert costs.
                starved := and(iszero(ok), lt(gas(), div(sent, 2)))
                ok := and(ok, iszero(lt(returndatasize(), 32)))
                result := mload(0)
            }
            if (starved) revert InsufficientGas();
            if (ok && result == bytes32(IERC1271.isValidSignature.selector)) return IERC1271.isValidSignature.selector;
        }
        return INVALID;
    }

    /// @notice Only operation 0 (CALL) is enabled. No signed or delegated execution.
    function execute(address to, uint256 value, bytes calldata data, uint8 operation)
        external
        payable
        returns (bytes memory)
    {
        if (msg.sender != owner() || msg.sender == address(0)) revert NoControl();
        if (operation != 0) revert UnsupportedOperation();
        if (to == address(0) || to == address(this)) revert InvalidTarget();
        emit Executed(++state, msg.sender, to, value);
        (bool ok, bytes memory result) = to.call{value: value}(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(result, 32), mload(result))
            }
        }
        return result;
    }

    receive() external payable {
        if (owner() == address(0)) revert NoControl();
    }

    function onERC721Received(address, address, uint256, bytes calldata) external view returns (bytes4) {
        if (owner() == address(0)) revert NoControl();
        return IERC721Receiver.onERC721Received.selector;
    }

    /// @notice ERC-1155 has no unchecked transfer, so the hooks decide whether the account can hold one.
    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external view returns (bytes4) {
        if (owner() == address(0)) revert NoControl();
        return this.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external
        view
        returns (bytes4)
    {
        if (owner() == address(0)) revert NoControl();
        return this.onERC1155BatchReceived.selector;
    }
}
