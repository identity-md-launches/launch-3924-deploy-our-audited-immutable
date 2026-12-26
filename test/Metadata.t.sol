// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture} from "./Fixture.sol";

contract MetadataTest is Fixture {
    string private constant JSON = "data:application/json;utf8,";
    string private constant SVG = "data:image/svg+xml;base64,";

    function withoutPrefix(string memory str, string memory prefix) private pure returns (string memory) {
        string[] memory parts = vm.split(str, prefix);
        assertEq(parts.length, 2);
        assertEq(parts[0], "");
        return parts[1];
    }

    function testCardsAreDistinctStableAndParseAsSingleJsonObjects() public {
        string[6] memory labels =
            ["Penrose kite", "Penrose dart", "Pinwheel", "ein-monotile Hat", "Loop-tile", "eintile-07"];
        bytes32[6] memory cards;
        for (uint8 i; i < 6; ++i) {
            uint256 id = mintFor(alice, i);
            string memory uri = registry.tokenURI(id);
            assertEq(registry.tokenURI(id), uri);
            string memory json = withoutPrefix(uri, JSON);
            assertEq(vm.parseJsonUint(json, ".tile_id"), id);
            assertEq(vm.parseJsonUint(json, ".layingOrder"), id);
            assertEq(vm.parseJsonUint(json, ".tileFamily"), i);
            assertEq(vm.parseJsonString(json, ".words"), labels[i]);
            assertEq(vm.parseJsonUint(json, ".place_value"), 1);
            assertEq(vm.parseJsonString(json, ".state"), "UNBOUND");
            assertEq(vm.parseJsonAddress(json, ".holder_address"), alice);
            assertFalse(vm.parseJsonBool(json, ".controlUnavailable"));
            assertEq(vm.parseJsonString(json, ".atDid"), "");
            assertEq(vm.parseJsonString(json, ".einPointer"), "");
            string memory card = withoutPrefix(vm.parseJsonString(json, ".image"), SVG);
            assertEq(bytes(card).length % 4, 0);
            assertTrue(bytes6(bytes(card)) == bytes6("PHN2Zy"));
            cards[i] = keccak256(bytes(card));
            for (uint256 j; j < i; ++j) {
                assertNotEq(cards[j], cards[i]);
            }
        }
    }

    function testGasAndMetadataAtMaximumLengthsAllFamilies() public {
        string memory did = string.concat("did:web:", repeat("z", 120));
        string memory pointer = string.concat("ein:", repeat("w", 252));
        uint256 maximum;
        for (uint8 f; f < 6; ++f) {
            uint256 id = mintFor(alice, f);
            address account = registry.createAccount(id, 0);
            vm.prank(alice);
            registry.collapse(id, account, did, pointer);
            vm.cool(address(registry));
            uint256 before = gasleft();
            (bool ok, bytes memory returned) =
                address(registry).staticcall{gas: 16_769_999}(abi.encodeCall(registry.tokenURI, (id)));
            uint256 spent = before - gasleft();
            if (spent > maximum) maximum = spent;
            assertTrue(ok);
            assertLt(spent, 16_770_000);
            string memory json = withoutPrefix(abi.decode(returned, (string)), JSON);
            assertEq(vm.parseJsonString(json, ".state"), "BOUND");
            assertEq(vm.parseJsonAddress(json, ".bound_key"), account);
            assertEq(vm.parseJsonString(json, ".atDid"), did);
            assertEq(vm.parseJsonString(json, ".einPointer"), pointer);
        }
        emit log_named_uint("Largest tested tokenURI call including return data", maximum);
    }

    function testMetadataAfterTransferAndExit() public {
        uint256 id = mintFor(alice, 0);
        address tba = address(bind(id));
        vm.prank(alice);
        registry.transferFrom(alice, bob, id);
        string memory moved = withoutPrefix(registry.tokenURI(id), JSON);
        assertEq(vm.parseJsonAddress(moved, ".holder_address"), bob);
        assertEq(vm.parseJsonAddress(moved, ".bound_key"), tba);
        assertEq(vm.parseJsonString(moved, ".atDid"), DID);
        vm.prank(bob);
        registry.exit(id);
        string memory archived = withoutPrefix(registry.tileURI(id), JSON);
        assertTrue(vm.parseJsonBool(archived, ".controlUnavailable"));
        assertEq(vm.parseJsonString(archived, ".state"), "BOUND");
        assertEq(vm.parseJsonAddress(archived, ".bound_key"), tba);
        assertEq(vm.parseJsonString(archived, ".einPointer"), EIN);
        assertNotEq(vm.parseJsonString(moved, ".image"), vm.parseJsonString(archived, ".image"));
    }
}
