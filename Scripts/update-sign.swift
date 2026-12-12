#!/usr/bin/env swift
import CryptoKit
import Foundation

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func sha256Digest(of fileURL: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
}

func usage() -> Never {
    fail("""
    Usage:
      update-sign.swift keygen
      MIBIVU_UPDATER_PRIVATE_KEY=<base64> update-sign.swift sign <file> [output.sig]
      update-sign.swift verify <file> <sig-file> <public-key-base64>
    """, code: 2)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }

switch command {
case "keygen":
    let privateKey = Curve25519.Signing.PrivateKey()
    let privB64 = privateKey.rawRepresentation.base64EncodedString()
    let pubB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    print("Public Key (Assets/Info.plist -> MibivuUpdaterPublicKey):")
    print(pubB64)
    print("")
    print("Private Key (GitHub Secret -> MIBIVU_UPDATER_PRIVATE_KEY, keep secret!):")
    print(privB64)

case "sign":
    guard args.count == 2 || args.count == 3 else { usage() }
    guard let rawPriv = ProcessInfo.processInfo.environment["MIBIVU_UPDATER_PRIVATE_KEY"]?
        .trimmingCharacters(in: .whitespacesAndNewlines),
          !rawPriv.isEmpty else {
        fail("Missing MIBIVU_UPDATER_PRIVATE_KEY environment variable.")
    }
    guard let privData = Data(base64Encoded: rawPriv),
          let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: privData) else {
        fail("Invalid MIBIVU_UPDATER_PRIVATE_KEY (expected base64-encoded 32-byte Ed25519 raw private key).")
    }
    let fileURL = URL(fileURLWithPath: args[1])
    let outputURL = URL(fileURLWithPath: args.count == 3 ? args[2] : args[1] + ".sig")
    do {
        let digest = try sha256Digest(of: fileURL)
        let signature = try privateKey.signature(for: digest)
        try (signature.base64EncodedString() + "\n").write(to: outputURL, atomically: true, encoding: .utf8)
    } catch {
        fail("Failed to sign \(fileURL.path): \(error.localizedDescription)")
    }

case "verify":
    guard args.count == 4 else { usage() }
    let fileURL = URL(fileURLWithPath: args[1])
    let sigURL = URL(fileURLWithPath: args[2])
    let pubB64 = args[3].trimmingCharacters(in: .whitespacesAndNewlines)
    guard let pubData = Data(base64Encoded: pubB64),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData) else {
        fail("Invalid Ed25519 public key.")
    }
    do {
        let sigText = try String(contentsOf: sigURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sigData = Data(base64Encoded: sigText), sigData.count == 64 else {
            fail("Invalid signature file: \(sigURL.path)")
        }
        let digest = try sha256Digest(of: fileURL)
        guard publicKey.isValidSignature(sigData, for: digest) else {
            fail("Signature verification failed for \(fileURL.path)")
        }
    } catch {
        fail("Failed to verify \(fileURL.path): \(error.localizedDescription)")
    }

default:
    usage()
}
