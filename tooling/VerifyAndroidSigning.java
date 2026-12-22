import java.io.InputStream;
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
            char[] keyPassword = properties.getProperty("keyPassword").toCharArray();
            KeyStore keyStore = null;
            for (String type : new String[] {"JKS", "PKCS12"}) {
                try {
                    KeyStore candidate = KeyStore.getInstance(type);
                    try (InputStream input = Files.newInputStream(storePath)) {
                        candidate.load(input, properties.getProperty("storePassword").toCharArray());
                    }
                    if (candidate.getKey(properties.getProperty("keyAlias"), keyPassword) instanceof PrivateKey) {
                        keyStore = candidate;
                        break;
                    }
                } catch (Exception ignored) {
                    // Probe the other Android-supported keystore format without exposing key material.
                }
            }
            if (keyStore == null) {
                throw new IllegalStateException();
            }
            System.out.println("Release signing properties, keystore and private key verified.");
        } catch (Exception error) {
            System.err.println("Release signing " + stage + " verification failed ("
                    + error.getClass().getSimpleName() + ").");
            System.exit(1);
        }
    }
}
