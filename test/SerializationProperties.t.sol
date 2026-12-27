// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry} from "./Fixture.sol";

contract SerializationPropertiesTest is Fixture {
    string private constant JSON_PREFIX = "data:application/json;utf8,";
    string private constant SVG_PREFIX = "data:image/svg+xml;base64,";
    string private constant DID_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:";
    string private constant POINTER_ALPHABET =
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/~@?=&+";

    function _strip(string memory value, string memory prefix) private pure returns (string memory) {
        string[] memory parts = vm.split(value, prefix);
        assertEq(parts.length, 2, "wrong or repeated data URI prefix");
        assertEq(parts[0], "", "prefix is not at the start");
        return parts[1];
    }

    function _suffix(bytes32 seed, uint256 length, bool pointer) private pure returns (string memory) {
        bytes memory alphabet = bytes(pointer ? POINTER_ALPHABET : DID_ALPHABET);
        bytes memory result = new bytes(length);
        result[0] = "A"; // A valid identifier is guaranteed without discarding fuzz cases.
        for (uint256 i = 1; i < length; ++i) {
            result[i] = alphabet[uint8(seed[i % 32]) % alphabet.length];
        }
        return string(result);
    }

    function _contains(bytes memory alphabet, bytes1 candidate) private pure returns (bool) {
        for (uint256 i; i < alphabet.length; ++i) {
            if (alphabet[i] == candidate) return true;
        }
        return false;
    }

    function _digit(bytes1 c) private pure returns (uint256) {
        if (c >= "A" && c <= "Z") return uint8(c) - uint8(bytes1("A"));
        if (c >= "a" && c <= "z") return uint8(c) - uint8(bytes1("a")) + 26;
        if (c >= "0" && c <= "9") return uint8(c) - uint8(bytes1("0")) + 52;
        if (c == "+") return 62;
        if (c == "/") return 63;
        if (c == "=") return 0;
        revert("invalid base64 alphabet");
    }

    /// @dev Independent decode plus Foundry's encoder checks canonical padding as well as payload.
    function _svg(string memory json) private pure returns (string memory) {
        string memory encoded = _strip(vm.parseJsonString(json, ".image"), SVG_PREFIX);
        bytes memory input = bytes(encoded);
        assertGt(input.length, 0);
        assertEq(input.length % 4, 0);
        uint256 size = input.length / 4 * 3;
        if (input[input.length - 1] == "=") --size;
        if (input[input.length - 2] == "=") --size;
        bytes memory output = new bytes(size);
        uint256 at;
        for (uint256 i; i < input.length; i += 4) {
            uint256 word = (_digit(input[i]) << 18) | (_digit(input[i + 1]) << 12) | (_digit(input[i + 2]) << 6)
                | _digit(input[i + 3]);
            if (at < size) output[at++] = bytes1(uint8(word >> 16));
            if (at < size) output[at++] = bytes1(uint8(word >> 8));
            if (at < size) output[at++] = bytes1(uint8(word));
        }
        assertEq(vm.toBase64(output), encoded, "noncanonical base64");
        string memory svg = string(output);
        assertEq(vm.indexOf(svg, '<svg xmlns="http://www.w3.org/2000/svg"'), 0);
        string[] memory end = vm.split(svg, "</svg>");
        assertEq(end.length, 2);
        assertEq(end[1], "");
        assertTrue(vm.indexOf(svg, "$PLACE 1") < output.length);
        assertTrue(vm.indexOf(svg, "<path ") < output.length);
        return svg;
    }

    /// forge-config: default.fuzz.runs = 512
    function testFuzzIdentityJsonRoundTripAndImageIsolation(
        bytes32 seed,
        uint256 didLength,
        uint256 pointerLength,
        uint8 familySeed,
        bool web
    ) public {
        uint8 family = uint8(bound(familySeed, 0, 5));
        string memory did = string.concat(web ? "did:web:" : "did:plc:", _suffix(seed, bound(didLength, 1, 120), false));
        string memory pointer = string.concat("ein:", _suffix(~seed, bound(pointerLength, 1, 252), true));
        uint256 id = mintFor(alice, family);
        bytes32 tileBefore = keccak256(abi.encode(registry.tile(id)));
        address account = registry.createAccount(id, bytes32(uint256(7)));
        vm.prank(alice);
        registry.collapse(id, account, did, pointer);

        string memory json = _strip(registry.tokenURI(id), JSON_PREFIX);
        assertEq(vm.parseJsonString(json, ".atDid"), did);
        assertEq(vm.parseJsonString(json, ".einPointer"), pointer);
        assertEq(vm.parseJsonUint(json, ".tile_id"), id);
        assertEq(vm.parseJsonUint(json, ".layingOrder"), id);
        assertEq(vm.parseJsonUint(json, ".tileFamily"), family);
        assertEq(vm.parseJsonUint(json, ".place_value"), 1);
        assertEq(vm.parseJsonString(json, ".state"), "BOUND");
        assertEq(vm.parseJsonAddress(json, ".bound_key"), account);
        string memory svg = _svg(json);

        // Change each identity field without changing length; both updates must be real changes.
        string memory nextDid =
            string.concat(web ? "did:plc:" : "did:web:", _suffix(seed, bytes(did).length - 8, false));
        bytes memory changedPointer = abi.encodePacked(pointer);
        changedPointer[4] = "B";
        vm.startPrank(alice);
        registry.updateDID(id, nextDid);
        registry.updateEinPointer(id, string(changedPointer));
        registry.transferFrom(alice, bob, id);
        vm.stopPrank();
        string memory moved = _strip(registry.tokenURI(id), JSON_PREFIX);
        assertEq(vm.parseJsonString(moved, ".atDid"), nextDid);
        assertEq(vm.parseJsonString(moved, ".einPointer"), string(changedPointer));
        assertEq(vm.parseJsonAddress(moved, ".holder_address"), bob);
        assertEq(_svg(moved), svg, "identity or ownership changed the drawing");
        assertEq(registry.bindingAt(id, 0).atDid, did);
        assertEq(registry.bindingAt(id, 0).einPointer, pointer);
        assertEq(keccak256(abi.encode(registry.tile(id))), tileBefore);
    }

    /// Exhausts the byte domain with a literal permitted alphabet as the oracle, including NUL,
    /// quotes, slashes, percent escapes, DEL and all non-ASCII bytes. No assume() filters inputs.
    function testEverySuffixByteEitherRoundTripsOrRevertsWithoutAppending() public {
        uint256 id = mintFor(alice, 0);
        bind(id);
        for (uint256 c; c <= 255; ++c) {
            string memory did = string(abi.encodePacked("did:web:A", bytes1(uint8(c))));
            uint256 versions = registry.bindingCount(id);
            uint256 transitions = registry.transitionCount(id);
            vm.prank(alice);
            if (!_contains(bytes(DID_ALPHABET), bytes1(uint8(c)))) {
                vm.expectRevert(PSTRegistry.InvalidDID.selector);
                registry.updateDID(id, did);
                assertEq(registry.bindingCount(id), versions);
                assertEq(registry.transitionCount(id), transitions);
            } else {
                registry.updateDID(id, did);
                assertEq(registry.bindingCount(id), versions + 1);
                assertEq(vm.parseJsonString(_strip(registry.tokenURI(id), JSON_PREFIX), ".atDid"), did);
            }
            string memory pointer = string(abi.encodePacked("ein:A", bytes1(uint8(c))));
            versions = registry.bindingCount(id);
            transitions = registry.transitionCount(id);
            vm.prank(alice);
            if (!_contains(bytes(POINTER_ALPHABET), bytes1(uint8(c)))) {
                vm.expectRevert(PSTRegistry.InvalidPointer.selector);
                registry.updateEinPointer(id, pointer);
                assertEq(registry.bindingCount(id), versions);
                assertEq(registry.transitionCount(id), transitions);
            } else {
                registry.updateEinPointer(id, pointer);
                assertEq(registry.bindingCount(id), versions + 1);
                assertEq(vm.parseJsonString(_strip(registry.tokenURI(id), JSON_PREFIX), ".einPointer"), pointer);
            }
        }
    }

    function testArchiveMetadataAndGasAfterTwoHundredFiftySixIdentityChanges() public {
        uint256 id = mintFor(alice, 5);
        address account = registry.createAccount(id, 0);
        string memory didA = string.concat("did:web:", repeat("a", 120));
        string memory didB = string.concat("did:web:", repeat("b", 120));
        string memory pointerA = string.concat("ein:", repeat("c", 252));
        string memory pointerB = string.concat("ein:", repeat("d", 252));
        vm.startPrank(alice);
        registry.collapse(id, account, didA, pointerA);
        for (uint256 i; i < 128; ++i) {
            registry.updateDID(id, i % 2 == 0 ? didB : didA);
            registry.updateEinPointer(id, i % 2 == 0 ? pointerB : pointerA);
        }
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 257);
        assertEq(registry.transitionCount(id), 258);
        vm.cool(address(registry));
        uint256 before = gasleft();
        (bool ok, bytes memory result) =
            address(registry).staticcall{gas: 16_769_999}(abi.encodeCall(registry.tokenURI, (id)));
        uint256 gasUsed = before - gasleft();
        assertTrue(ok, "history made metadata exceed the view gas budget");
        assertLt(gasUsed, 16_770_000);
        emit log_named_uint("tokenURI after 256 identity edits", gasUsed);
        string memory json = _strip(abi.decode(result, (string)), JSON_PREFIX);
        assertEq(vm.parseJsonString(json, ".atDid"), didA);
        assertEq(vm.parseJsonString(json, ".einPointer"), pointerA);
        string memory svg = _svg(json);
        vm.prank(alice);
        registry.exit(id);
        string memory archive = _strip(registry.tileURI(id), JSON_PREFIX);
        assertEq(registry.bindingCount(id), 257);
        assertEq(registry.transitionCount(id), 259);
        assertTrue(vm.parseJsonBool(archive, ".controlUnavailable"));
        assertEq(vm.parseJsonString(archive, ".atDid"), didA);
        assertEq(vm.parseJsonString(archive, ".einPointer"), pointerA);
        assertEq(vm.parseJsonAddress(archive, ".bound_key"), account);
        assertEq(vm.parseJsonString(archive, ".state"), "BOUND");
        string memory archivedSvg = _svg(archive);
        assertNotEq(svg, archivedSvg);
        assertTrue(vm.indexOf(archivedSvg, "CONTROL UNAVAILABLE") < bytes(archivedSvg).length);
    }
}
