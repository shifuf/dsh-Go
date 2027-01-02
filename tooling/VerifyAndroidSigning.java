import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.util.Properties;

public class VerifyAndroidSigning {
    public static void main(String[] args) {
        String stage = "configuration";
        try {
            Path propertiesPath = Path.of(args[0]).toAbsolutePath();
            Properties properties = new Properties();
            try (InputStream input = Files.newInputStream(propertiesPath)) {
                properties.load(input);
            }
            Path storePath = Path.of(properties.getProperty("storeFile"));
            if (!storePath.isAbsolute()) {
                storePath = propertiesPath.getParent().resolve("app").resolve(storePath);
            }
            stage = "private key";
            String alias = properties.getProperty("keyAlias");
            char[] keyPassword = properties.getProperty("keyPassword").toCharArray();
            char[] storePassword = properties.getProperty("storePassword").toCharArray();
            boolean keystoreLoaded = false;
            boolean aliasExists = false;
            boolean aliasIsPrivateKey = false;
            boolean keyPasswordMatches = false;
            boolean privateKeyUsesStorePassword = false;
            boolean replaceKeyPassword = false;
            for (String type : new String[] {"JKS", "PKCS12"}) {
                try {
                    KeyStore candidate = KeyStore.getInstance(type);
                    try (InputStream input = Files.newInputStream(storePath)) {
                        candidate.load(input, storePassword);
                    }
                    keystoreLoaded = true;
                    aliasExists |= candidate.containsAlias(alias);
                    if (candidate.isKeyEntry(alias)) {
                        aliasIsPrivateKey = true;
                        try {
                            keyPasswordMatches |= candidate.getKey(alias, keyPassword) instanceof PrivateKey;
                        } catch (Exception ignored) {
                            // Check whether the key uses the keystore password for a precise diagnostic.
                        }
                        if (!keyPasswordMatches) {
                            try {
                                privateKeyUsesStorePassword |= candidate.getKey(alias, storePassword) instanceof PrivateKey;
                            } catch (Exception ignored) {
                                // The configured alias may use a third password.
                            }
                        }
                    }
                } catch (Exception ignored) {
                    // Probe the other Android-supported keystore format without exposing key material.
                }
            }
            stage = "private key password";
            if (!keystoreLoaded) {
                stage = "keystore password";
                throw new java.security.KeyStoreException();
            }
            if (!aliasExists) {
                stage = "configured alias";
                throw new java.security.KeyStoreException();
            }
            if (!aliasIsPrivateKey) {
                stage = "configured alias private key";
                throw new java.security.KeyStoreException();
            }
            if (!keyPasswordMatches && privateKeyUsesStorePassword) {
                replaceKeyPassword = true;
            }
            if (!keyPasswordMatches && !replaceKeyPassword) {
                throw new java.security.UnrecoverableKeyException();
            }
            if (replaceKeyPassword) {
                properties.setProperty("keyPassword", new String(storePassword));
                try (OutputStream output = Files.newOutputStream(propertiesPath)) {
                    properties.store(output, null);
                }
            }
            System.out.println("Release signing properties, keystore and private key verified.");
        } catch (Exception error) {
            System.err.println("Release signing " + stage + " verification failed ("
                    + error.getClass().getSimpleName() + ").");
            System.exit(1);
        }
    }
}
