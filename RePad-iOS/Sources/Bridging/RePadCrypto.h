#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RePadCertBundle : NSObject
@property (nonatomic, copy) NSData *certPEM;
@property (nonatomic, copy) NSData *keyPEM;
@property (nonatomic, copy) NSData *p12Data;
@end

@interface RePadCrypto : NSObject

/// Generate a fresh RSA-2048 self-signed X.509 certificate, private key PEM, and PKCS#12 bundle.
+ (nullable RePadCertBundle *)generateClientCertificateWithPassword:(NSString *)password;

/// Generate cryptographically secure random bytes.
+ (NSData *)randomBytes:(NSUInteger)length;

/// Compute SHA-256 digest.
+ (NSData *)sha256:(NSData *)data;

/// AES-128-ECB encrypt without padding (input length must be a multiple of 16).
+ (nullable NSData *)aes128EcbEncrypt:(NSData *)plaintext key:(NSData *)key;

/// AES-128-ECB decrypt without padding (input length must be a multiple of 16).
+ (nullable NSData *)aes128EcbDecrypt:(NSData *)ciphertext key:(NSData *)key;

/// Extract raw signature bytes from a PEM-encoded X.509 certificate.
+ (nullable NSData *)x509SignatureFromCertPEM:(NSData *)certPEM;

/// Sign data using RSA-SHA256 with a PEM-encoded private key.
+ (nullable NSData *)signSHA256:(NSData *)data privateKeyPEM:(NSData *)keyPEM;

/// Verify an RSA-SHA256 signature using a PEM-encoded X.509 certificate.
+ (BOOL)verifySHA256:(NSData *)data signature:(NSData *)signature certPEM:(NSData *)certPEM;

@end

NS_ASSUME_NONNULL_END
