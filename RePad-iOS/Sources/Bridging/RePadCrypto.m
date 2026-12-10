#import "RePadCrypto.h"

#import <openssl/bio.h>
#import <openssl/err.h>
#import <openssl/evp.h>
#import <openssl/pem.h>
#import <openssl/pkcs12.h>
#import <openssl/rand.h>
#import <openssl/rsa.h>
#import <openssl/sha.h>
#import <openssl/x509.h>

@implementation RePadCertBundle
@end

@implementation RePadCrypto

+ (nullable RePadCertBundle *)generateClientCertificateWithPassword:(NSString *)password {
    EVP_PKEY *pkey = EVP_RSA_gen(2048);
    if (!pkey) {
        return nil;
    }

    X509 *x509 = X509_new();
    if (!x509) {
        EVP_PKEY_free(pkey);
        return nil;
    }

    X509_set_version(x509, 2);
    ASN1_INTEGER_set(X509_get_serialNumber(x509), 1);
    X509_gmtime_adj(X509_get_notBefore(x509), -60 * 60 * 24);
    X509_gmtime_adj(X509_get_notAfter(x509), 60L * 60L * 24L * 365L * 20L);
    X509_set_pubkey(x509, pkey);

    X509_NAME *name = X509_get_subject_name(x509);
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)"NVIDIA GameStream Client", -1, -1, 0);
    X509_set_issuer_name(x509, name);

    if (X509_sign(x509, pkey, EVP_sha256()) == 0) {
        X509_free(x509);
        EVP_PKEY_free(pkey);
        return nil;
    }

    // Export cert PEM
    BIO *certBio = BIO_new(BIO_s_mem());
    PEM_write_bio_X509(certBio, x509);
    char *certPtr = NULL;
    long certLen = BIO_get_mem_data(certBio, &certPtr);
    NSData *certPEM = [NSData dataWithBytes:certPtr length:(NSUInteger)certLen];
    BIO_free(certBio);

    // Export key PEM
    BIO *keyBio = BIO_new(BIO_s_mem());
    PEM_write_bio_PrivateKey(keyBio, pkey, NULL, NULL, 0, NULL, NULL);
    char *keyPtr = NULL;
    long keyLen = BIO_get_mem_data(keyBio, &keyPtr);
    NSData *keyPEM = [NSData dataWithBytes:keyPtr length:(NSUInteger)keyLen];
    BIO_free(keyBio);

    // Export PKCS#12 using AES-256-CBC (compatible with OpenSSL 3 default provider & iOS 16+ SecPKCS12Import)
    PKCS12 *p12 = PKCS12_create(password.UTF8String, "RePad Client", pkey, x509, NULL,
                                NID_aes_256_cbc, NID_aes_256_cbc, 2048, 2048, 0);
    NSData *p12Data = nil;
    if (p12) {
        BIO *p12Bio = BIO_new(BIO_s_mem());
        i2d_PKCS12_bio(p12Bio, p12);
        char *p12Ptr = NULL;
        long p12Len = BIO_get_mem_data(p12Bio, &p12Ptr);
        p12Data = [NSData dataWithBytes:p12Ptr length:(NSUInteger)p12Len];
        BIO_free(p12Bio);
        PKCS12_free(p12);
    }

    X509_free(x509);
    EVP_PKEY_free(pkey);

    if (!certPEM || !keyPEM || !p12Data) {
        return nil;
    }

    RePadCertBundle *bundle = [[RePadCertBundle alloc] init];
    bundle.certPEM = certPEM;
    bundle.keyPEM = keyPEM;
    bundle.p12Data = p12Data;
    return bundle;
}

+ (NSData *)randomBytes:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    RAND_bytes(data.mutableBytes, (int)length);
    return data;
}

+ (NSData *)sha256:(NSData *)data {
    unsigned char digest[SHA256_DIGEST_LENGTH];
    SHA256(data.bytes, data.length, digest);
    return [NSData dataWithBytes:digest length:SHA256_DIGEST_LENGTH];
}

+ (nullable NSData *)aes128EcbEncrypt:(NSData *)plaintext key:(NSData *)key {
    if (key.length < 16 || (plaintext.length % 16) != 0) {
        return nil;
    }
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return nil;

    NSMutableData *out = [NSMutableData dataWithLength:plaintext.length + 16];
    int outLen1 = 0, outLen2 = 0;
    BOOL ok = EVP_EncryptInit_ex(ctx, EVP_aes_128_ecb(), NULL, key.bytes, NULL) == 1
        && EVP_CIPHER_CTX_set_padding(ctx, 0) == 1
        && EVP_EncryptUpdate(ctx, out.mutableBytes, &outLen1, plaintext.bytes, (int)plaintext.length) == 1
        && EVP_EncryptFinal_ex(ctx, (unsigned char *)out.mutableBytes + outLen1, &outLen2) == 1;
    EVP_CIPHER_CTX_free(ctx);

    if (!ok) return nil;
    out.length = (NSUInteger)(outLen1 + outLen2);
    return out;
}

+ (nullable NSData *)aes128EcbDecrypt:(NSData *)ciphertext key:(NSData *)key {
    if (key.length < 16 || (ciphertext.length % 16) != 0) {
        return nil;
    }
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return nil;

    NSMutableData *out = [NSMutableData dataWithLength:ciphertext.length + 16];
    int outLen1 = 0, outLen2 = 0;
    BOOL ok = EVP_DecryptInit_ex(ctx, EVP_aes_128_ecb(), NULL, key.bytes, NULL) == 1
        && EVP_CIPHER_CTX_set_padding(ctx, 0) == 1
        && EVP_DecryptUpdate(ctx, out.mutableBytes, &outLen1, ciphertext.bytes, (int)ciphertext.length) == 1
        && EVP_DecryptFinal_ex(ctx, (unsigned char *)out.mutableBytes + outLen1, &outLen2) == 1;
    EVP_CIPHER_CTX_free(ctx);

    if (!ok) return nil;
    out.length = (NSUInteger)(outLen1 + outLen2);
    return out;
}

+ (nullable NSData *)x509SignatureFromCertPEM:(NSData *)certPEM {
    BIO *bio = BIO_new_mem_buf(certPEM.bytes, (int)certPEM.length);
    if (!bio) return nil;
    X509 *cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (!cert) return nil;

    const ASN1_BIT_STRING *sig = NULL;
    X509_get0_signature(&sig, NULL, cert);
    NSData *result = nil;
    if (sig && sig->data && sig->length > 0) {
        result = [NSData dataWithBytes:sig->data length:(NSUInteger)sig->length];
    }
    X509_free(cert);
    return result;
}

+ (nullable NSData *)signSHA256:(NSData *)data privateKeyPEM:(NSData *)keyPEM {
    BIO *bio = BIO_new_mem_buf(keyPEM.bytes, (int)keyPEM.length);
    if (!bio) return nil;
    EVP_PKEY *pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (!pkey) return nil;

    EVP_MD_CTX *mdCtx = EVP_MD_CTX_new();
    size_t sigLen = 0;
    NSData *result = nil;
    if (mdCtx
        && EVP_DigestSignInit(mdCtx, NULL, EVP_sha256(), NULL, pkey) == 1
        && EVP_DigestSignUpdate(mdCtx, data.bytes, data.length) == 1
        && EVP_DigestSignFinal(mdCtx, NULL, &sigLen) == 1) {
        NSMutableData *sig = [NSMutableData dataWithLength:sigLen];
        if (EVP_DigestSignFinal(mdCtx, sig.mutableBytes, &sigLen) == 1) {
            sig.length = sigLen;
            result = sig;
        }
    }
    if (mdCtx) EVP_MD_CTX_free(mdCtx);
    EVP_PKEY_free(pkey);
    return result;
}

+ (BOOL)verifySHA256:(NSData *)data signature:(NSData *)signature certPEM:(NSData *)certPEM {
    BIO *bio = BIO_new_mem_buf(certPEM.bytes, (int)certPEM.length);
    if (!bio) return NO;
    X509 *cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
    BIO_free(bio);
    if (!cert) return NO;

    EVP_PKEY *pkey = X509_get_pubkey(cert);
    X509_free(cert);
    if (!pkey) return NO;

    EVP_MD_CTX *mdCtx = EVP_MD_CTX_new();
    BOOL ok = NO;
    if (mdCtx
        && EVP_DigestVerifyInit(mdCtx, NULL, EVP_sha256(), NULL, pkey) == 1
        && EVP_DigestVerifyUpdate(mdCtx, data.bytes, data.length) == 1
        && EVP_DigestVerifyFinal(mdCtx, signature.bytes, signature.length) == 1) {
        ok = YES;
    }
    if (mdCtx) EVP_MD_CTX_free(mdCtx);
    EVP_PKEY_free(pkey);
    return ok;
}

@end
