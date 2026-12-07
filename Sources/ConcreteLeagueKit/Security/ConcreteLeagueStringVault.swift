// ConcreteLeagueStringVault.swift
// Compile-time string obfuscation for the ConcreteLeagueFlow SDK.
//
// The AppFactory pipeline (``inject.py``, opt-in via
// ``security.obfuscate_strings``) XOR-encodes the backend domain and
// the API path suffixes against a per-build random key and bakes the
// byte arrays into ``ConcreteLeagueAppConfig.vault`` / ``ConcreteLeagueAppConfig.vaultKey``. The
// plaintext is not embedded as a readable literal in the shipped binary.
// Every production build is configured with its own application domain;
// the SDK does not contain a shared production hostname.
//
// When the vault is empty (default SDK / dev / unit tests) callers fall
// back to the plaintext ``*Plain`` constants in ``ConcreteLeagueAppConfig`` → the SDK
// behaves byte-for-byte as before obfuscation existed.

import Foundation

enum ConcreteLeagueStringVault {

    /// XOR-deobfuscate ``blob`` with the repeating ``key`` and decode
    /// the result as UTF-8.
    ///
    /// Returns ``nil`` when either input is empty — the caller treats
    /// that as "obfuscation disabled" and uses its plaintext fallback.
    /// Decoding is lenient (``String(decoding:as:)`` never throws); a
    /// corrupt blob yields garbage rather than a crash, which is the
    /// safe failure mode for a network-path constant.
    static func reveal(_ blob: [UInt8], key: [UInt8]) -> String? {
        guard !blob.isEmpty, !key.isEmpty else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(blob.count)
        for i in 0..<blob.count {
            out.append(blob[i] ^ key[i % key.count])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
