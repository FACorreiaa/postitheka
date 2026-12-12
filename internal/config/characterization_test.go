package config

import (
	"os"
	"reflect"
	"strings"
	"testing"
	"time"
)

// fullEnv sets every variable the loader reads to something that is not its
// default, and fullConfig is what must come out. A misspelled env tag reads as
// unset and silently yields the default, so a variable missing here is a
// variable nothing checks.
var fullEnv = map[string]string{
	"GO_ENV":                 "production",
	"LISTEN_ADDR":            ":9999",
	"PUBLIC_URL":             "https://app.example/",
	"DATABASE_URL":           "postgres://u:p@db/x",
	"AUTO_MIGRATE":           "true", // production defaults to false
	"TOKEN_ENCRYPTION_KEY":   "sealing-key",
	"S3_ENDPOINT":            "s3.example",
	"S3_REGION":              "weur",
	"S3_BUCKET":              "bucket",
	"S3_ACCESS_KEY":          "s3-access",
	"S3_SECRET_KEY":          "s3-secret",
	"S3_USE_SSL":             "false",
	"PUBLISH_WORKERS":        "7",
	"LINKEDIN_CLIENT_ID":     "li-id",
	"LINKEDIN_CLIENT_SECRET": "li-secret",
	"THREADS_APP_ID":         "th-id",
	"THREADS_APP_SECRET":     "th-secret",
	"INSTAGRAM_APP_ID":       "ig-id",
	"INSTAGRAM_APP_SECRET":   "ig-secret",
	"FACEBOOK_APP_ID":        "fb-id",
	"FACEBOOK_APP_SECRET":    "fb-secret",
	"X_CLIENT_ID":            "x-id",
	"X_CLIENT_SECRET":        "x-secret",
	"TIKTOK_CLIENT_KEY":      "tt-key",
	"TIKTOK_CLIENT_SECRET":   "tt-secret",
	"POSTHOG_API_KEY":        "ph-key",
	"POSTHOG_HOST":           "https://ph.example/",
	"MASCOT_3D_MODEL_URL":    "https://cdn.example/m.glb",
	"APPLE_BUNDLE_IDS":       "one.app, two.app,,",
	"APPLE_WEB_CLIENT_ID":    "apple-web",
	"GOOGLE_IOS_CLIENT_IDS":  "g-ios-1,g-ios-2",
	"GOOGLE_WEB_CLIENT_ID":   "g-web",
	"LOG_LEVEL":              "debug",
	"LOG_FORMAT":             "text", // production defaults to json
	"SHUTDOWN_TIMEOUT":       "2m",
}

func fullConfig() Config {
	return Config{
		Env: "production", ListenAddr: ":9999", PublicURL: "https://app.example",
		DatabaseURL: "postgres://u:p@db/x", AutoMigrate: true, TokenEncryptionKey: "sealing-key",
		S3Endpoint: "s3.example", S3Region: "weur", S3Bucket: "bucket",
		S3AccessKey: "s3-access", S3SecretKey: "s3-secret", S3UseSSL: false,
		PublishWorkers:   7,
		LinkedInClientID: "li-id", LinkedInClientSecret: "li-secret",
		ThreadsAppID: "th-id", ThreadsAppSecret: "th-secret",
		InstagramAppID: "ig-id", InstagramAppSecret: "ig-secret",
		FacebookAppID: "fb-id", FacebookAppSecret: "fb-secret",
		XClientID: "x-id", XClientSecret: "x-secret",
		TikTokClientKey: "tt-key", TikTokClientSecret: "tt-secret",
		PostHogAPIKey: "ph-key", PostHogHost: "https://ph.example",
		Mascot3DModelURL: "https://cdn.example/m.glb",
		AppleBundleIDs:   []string{"one.app", "two.app"}, AppleWebClientID: "apple-web",
		GoogleIOSClientIDs: []string{"g-ios-1", "g-ios-2"}, GoogleWebClientID: "g-web",
		LogLevel: "debug", LogFormat: "text", ShutdownTimeout: 2 * time.Minute,
	}
}

// defaults is a development environment with only the database set.
func defaults() Config {
	return Config{
		Env: "development", ListenAddr: ":8095", PublicURL: "http://localhost:8095",
		DatabaseURL: "postgres://u:p@db/x", AutoMigrate: true,
		S3Region: "auto", S3UseSSL: true, PublishWorkers: 4,
		PostHogHost: "https://eu.i.posthog.com",
		LogLevel:    "info", LogFormat: "text", ShutdownTimeout: 30 * time.Second,
	}
}

// onlyEnv removes every variable the loader knows, then sets vars.
func onlyEnv(t *testing.T, vars map[string]string) {
	t.Helper()
	for k := range fullEnv {
		t.Setenv(k, "") // so the test restores it
		if err := os.Unsetenv(k); err != nil {
			t.Fatal(err)
		}
	}
	for k, v := range vars {
		t.Setenv(k, v)
	}
}

func TestEveryVariableReachesItsField(t *testing.T) {
	onlyEnv(t, fullEnv)
	got, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if want := fullConfig(); !reflect.DeepEqual(got, want) {
		t.Errorf("got  %+v\nwant %+v", got, want)
	}
}

// Unset, set to nothing, and set to spaces all mean "use the default", for text
// and for numbers alike.
func TestBlankMeansDefault(t *testing.T) {
	for name, blank := range map[string]*string{"unset": nil, "empty": new(""), "spaces": new("  ")} {
		t.Run(name, func(t *testing.T) {
			vars := map[string]string{}
			if blank != nil {
				for k := range fullEnv {
					vars[k] = *blank
				}
			}
			vars["DATABASE_URL"] = "postgres://u:p@db/x"
			onlyEnv(t, vars)
			got, err := LoadForMigrate()
			if err != nil {
				t.Fatal(err)
			}
			if want := defaults(); !reflect.DeepEqual(got, want) {
				t.Errorf("got  %+v\nwant %+v", got, want)
			}
		})
	}
}

func TestValuesAreTrimmed(t *testing.T) {
	vars := map[string]string{}
	for k, v := range fullEnv {
		vars[k] = "  " + v + " "
	}
	onlyEnv(t, vars)
	got, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	want := fullConfig()
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got  %+v\nwant %+v", got, want)
	}
}

// Whoever reads the boot error has to know which variable to fix.
func TestAnUnreadableValueNamesItsVariable(t *testing.T) {
	for _, key := range []string{"AUTO_MIGRATE", "S3_USE_SSL", "PUBLISH_WORKERS", "SHUTDOWN_TIMEOUT"} {
		t.Run(key, func(t *testing.T) {
			onlyEnv(t, fullEnv)
			t.Setenv(key, "banana")
			_, err := Load()
			if err == nil || !strings.Contains(err.Error(), key) || !strings.Contains(err.Error(), "banana") {
				t.Errorf("got %v, want an error naming %s and its value", err, key)
			}
		})
	}
}
