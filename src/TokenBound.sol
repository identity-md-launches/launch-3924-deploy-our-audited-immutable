// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @dev The external, immutable ERC-6551 singleton. The collection never deploys a proxy.
interface IERC6551Registry {
    function account(address implementation, bytes32 salt, uint256 chainId, address collection, uint256 id)
        external
        view
        returns (address);

    function createAccount(address implementation, bytes32 salt, uint256 chainId, address collection, uint256 id)
        external
        returns (address);
}

interface IPSTControl {
    function control(uint256 id) external view returns (address holder, address active, uint256 revision);
}

/// @dev ERC-6551 byte layout. Verify both provenance and runtime, never a
/// user-supplied contract's unsupported claim to implement token().
library TokenBound {
    address internal constant REGISTRY = 0x000000006551c19487814612e58FE06813775758;
    bytes32 internal constant REGISTRY_HASH = 0xda1d5b06e579f9e42e59b00fbc22939896ecb38dc8830d40de0a2508fecd6735;
    bytes10 private constant HEADER = hex"363d3d373d3d3d363d73";
    bytes15 private constant FOOTER = hex"5af43d82803e903d91602b57fd5bf3";
    uint256 private constant ACCOUNT_LENGTH = 173;

    function runtime(address implementation, bytes32 salt, uint256 id) internal view returns (bytes memory) {
        return
            abi.encodePacked(HEADER, implementation, FOOTER, salt, block.chainid, uint256(uint160(address(this))), id);
    }

    function predict(address implementation, bytes32 salt, uint256 id) internal view returns (address) {
        bytes32 initHash = keccak256(bytes.concat(hex"3d60ad80600a3d3981f3", runtime(implementation, salt, id)));
        bytes32 digest = keccak256(abi.encodePacked(hex"ff", REGISTRY, salt, initHash));
        return address(uint160(uint256(digest)));
    }

    function isAccount(address target) internal view returns (bool) {
        if (target.code.length != ACCOUNT_LENGTH) return false;
        bytes10 header;
        bytes15 footer;
        assembly ("memory-safe") {
            extcodecopy(target, 0, 0, 45)
            header := mload(0)
            footer := mload(30)
        }
        return header == HEADER && footer == FOOTER;
    }

    function saltOf(address target) internal view returns (bytes32 salt) {
        assembly ("memory-safe") {
            extcodecopy(target, 0, 45, 32)
            salt := mload(0)
        }
    }

    function token() internal view returns (uint256 chainId, address collection, uint256 id) {
        if (address(this).code.length != ACCOUNT_LENGTH) return (0, address(0), 0);
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            extcodecopy(address(), ptr, 77, 96)
            chainId := mload(ptr)
            collection := mload(add(ptr, 32))
            id := mload(add(ptr, 64))
        }
    }
}
