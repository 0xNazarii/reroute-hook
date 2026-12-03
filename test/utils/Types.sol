// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.26;

/// @dev A list of users to be used in tests
struct Users {
    /// @dev The default admin user
    UserData admin;
    /// @dev The route setter's beneficiary, standing in for a block builder
    UserData builder;
    /// @dev Random user
    UserData alice;
    /// @dev Malicious user
    UserData eve;
}

/// @dev User data
struct UserData {
    /// @dev The name of the user, used to create the private/public key pair
    string name;
    /// @dev The account address of the user
    address payable account;
    /// @dev The private key of the user
    uint256 privateKey;
}
