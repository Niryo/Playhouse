#include <openssl/evp.h>

static inline int playhouse_ed25519_verify(const unsigned char *key, size_t key_size,
                                           const unsigned char *message, size_t message_size,
                                           const unsigned char *signature, size_t signature_size) {
    if (key_size != 32 || signature_size != 64) return 0;
    EVP_PKEY *public_key = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, key, key_size);
    if (!public_key) return 0;
    EVP_MD_CTX *context = EVP_MD_CTX_new();
    int verified = context &&
        EVP_DigestVerifyInit(context, NULL, NULL, NULL, public_key) == 1 &&
        EVP_DigestVerify(context, signature, signature_size, message, message_size) == 1;
    EVP_MD_CTX_free(context);
    EVP_PKEY_free(public_key);
    return verified;
}
