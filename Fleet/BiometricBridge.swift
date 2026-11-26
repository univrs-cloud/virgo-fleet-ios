import CryptoKit
import DeviceCheck
import Foundation
import LocalAuthentication
import Security

@MainActor
final class BiometricBridge {
	private static let credentialIdKey = "biometricCredentialId"
	private static let tagPrefix = "cloud.univrs.fleet.biometric."
	private static let publicKeyPrefix = Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00])

	private enum PromptError: Error {
		case cancelled
		case failed(String)
	}

	private struct KeyError: Error {}

	private let preferences = UserDefaults.standard
	private var isPrompting = false

	func handle(_ data: String) async -> String? {
		guard let request = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else {
			return nil
		}
		let id = request["id"] as? String ?? ""
		let action = request["action"] as? String ?? ""
		let challenge = request["challenge"] as? String ?? ""
		var body: [String: Any]
		switch action {
		case "status":
			body = status()
		case "enroll":
			body = await enroll(challenge)
		case "sign":
			body = await signIn(challenge)
		case "forget":
			forget()
			body = Self.succeeded()
		default:
			body = Self.failed("This action is not supported.")
		}
		body["id"] = id
		guard let json = try? JSONSerialization.data(withJSONObject: body) else {
			return nil
		}
		return String(data: json, encoding: .utf8)
	}

	private func status() -> [String: Any] {
		let isAvailable = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) && DCAppAttestService.shared.isSupported
		var isEnrolled = false
		if let credentialId = preferences.string(forKey: Self.credentialIdKey) {
			isEnrolled = Self.privateKey(tag: Self.tag(credentialId), context: Self.silentContext()) != nil
		}
		return ["available": isAvailable, "enrolled": isEnrolled]
	}

	private func enroll(_ challenge: String) async -> [String: Any] {
		if isPrompting {
			return Self.failed("Biometric sign-in is already open.")
		}
		if challenge.isEmpty {
			return Self.failed("Could not set up biometric sign-in. Try again.")
		}
		isPrompting = true
		defer {
			isPrompting = false
		}
		let credentialId = UUID().uuidString.lowercased()
		let tag = Self.tag(credentialId)
		let publicKey: Data
		let attestation: Data
		do {
			publicKey = try Self.createKey(tag: tag)
			let service = DCAppAttestService.shared
			let keyId = try await service.generateKey()
			attestation = try await service.attestKey(keyId, clientDataHash: Data(SHA256.hash(data: Data(challenge.utf8) + publicKey)))
		} catch {
			Self.deleteKey(tag: tag)
			return Self.failed("Could not set up biometric sign-in on this phone.")
		}
		do {
			let signature = try await Self.unlockAndSign(challenge, tag: tag, title: "Turn on biometric sign-in")
			if let previous = preferences.string(forKey: Self.credentialIdKey) {
				Self.deleteKey(tag: Self.tag(previous))
			}
			preferences.set(credentialId, forKey: Self.credentialIdKey)
			var body = Self.succeeded()
			body["credentialId"] = credentialId
			body["publicKey"] = Self.encode(publicKey)
			body["signature"] = Self.encode(signature)
			body["attestation"] = Self.encode(attestation)
			return body
		} catch PromptError.cancelled {
			Self.deleteKey(tag: tag)
			return Self.cancelled()
		} catch PromptError.failed(let message) {
			Self.deleteKey(tag: tag)
			return Self.failed(message)
		} catch {
			Self.deleteKey(tag: tag)
			return Self.failed("Biometric sign-in didn't work. Try again.")
		}
	}

	private func signIn(_ challenge: String) async -> [String: Any] {
		if isPrompting {
			return Self.failed("Biometric sign-in is already open.")
		}
		guard let credentialId = preferences.string(forKey: Self.credentialIdKey), !challenge.isEmpty else {
			return Self.failed("Biometric sign-in is not set up on this phone.")
		}
		let tag = Self.tag(credentialId)
		guard Self.privateKey(tag: tag, context: Self.silentContext()) != nil else {
			forget()
			return Self.failed("Biometric sign-in is not set up on this phone.")
		}
		isPrompting = true
		defer {
			isPrompting = false
		}
		do {
			let signature = try await Self.unlockAndSign(challenge, tag: tag, title: "Sign in to univrs Fleet")
			var body = Self.succeeded()
			body["credentialId"] = credentialId
			body["signature"] = Self.encode(signature)
			return body
		} catch PromptError.cancelled {
			return Self.cancelled()
		} catch PromptError.failed(let message) {
			return Self.failed(message)
		} catch {
			return Self.failed("Biometric sign-in didn't work. Sign in with your password.")
		}
	}

	private func forget() {
		if let credentialId = preferences.string(forKey: Self.credentialIdKey) {
			Self.deleteKey(tag: Self.tag(credentialId))
		}
		preferences.removeObject(forKey: Self.credentialIdKey)
	}

	private static func unlockAndSign(_ challenge: String, tag: String, title: String) async throws -> Data {
		let context = LAContext()
		context.localizedFallbackTitle = "Use password"
		do {
			_ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: title)
		} catch let error as LAError where [.userCancel, .appCancel, .systemCancel, .userFallback].contains(error.code) {
			throw PromptError.cancelled
		} catch {
			throw PromptError.failed(error.localizedDescription)
		}
		var error: Unmanaged<CFError>?
		guard let key = privateKey(tag: tag, context: context), let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(challenge.utf8) as CFData, &error) as Data? else {
			throw PromptError.failed("Biometric sign-in didn't work. Try again.")
		}
		return signature
	}

	private static func createKey(tag: String) throws -> Data {
		var error: Unmanaged<CFError>?
		guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &error) else {
			throw KeyError()
		}
		let attributes: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
			kSecAttrKeySizeInBits as String: 256,
			kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
			kSecPrivateKeyAttrs as String: [
				kSecAttrIsPermanent as String: true,
				kSecAttrApplicationTag as String: Data(tag.utf8),
				kSecAttrAccessControl as String: access
			]
		]
		guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error), let publicKey = SecKeyCopyPublicKey(privateKey), let raw = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
			throw KeyError()
		}
		return publicKeyPrefix + raw
	}

	private static func privateKey(tag: String, context: LAContext) -> SecKey? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassKey,
			kSecAttrApplicationTag as String: Data(tag.utf8),
			kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
			kSecReturnRef as String: true,
			kSecUseAuthenticationContext as String: context
		]
		var item: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item else {
			return nil
		}
		return (item as! SecKey)
	}

	private static func deleteKey(tag: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassKey,
			kSecAttrApplicationTag as String: Data(tag.utf8)
		]
		SecItemDelete(query as CFDictionary)
	}

	private static func silentContext() -> LAContext {
		let context = LAContext()
		context.interactionNotAllowed = true
		return context
	}

	private static func tag(_ credentialId: String) -> String {
		return tagPrefix + credentialId
	}

	private static func encode(_ data: Data) -> String {
		return data.base64EncodedString()
			.replacingOccurrences(of: "+", with: "-")
			.replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}

	private static func succeeded() -> [String: Any] {
		return ["status": "succeeded"]
	}

	private static func cancelled() -> [String: Any] {
		return ["status": "cancelled"]
	}

	private static func failed(_ message: String) -> [String: Any] {
		return ["status": "failed", "message": message]
	}
}
