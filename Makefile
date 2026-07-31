APP_NAME   = GitHubBarNotifier
CONFIG     = release
BUILD_DIR  = build
BUNDLE     = $(BUILD_DIR)/$(APP_NAME).app
BIN_SRC    = .build/$(CONFIG)/$(APP_NAME)
PLIST_SRC  = Resources/Info.plist
# SwiftPM-generated resource bundle (Octicon SVGs etc.), placed in the
# standard Contents/Resources location — Octicon.swift resolves it via
# Bundle.main.resourceURL rather than the generated Bundle.module accessor,
# which expects a flat non-bundled layout and fails codesign's sealed-bundle
# check if placed at the .app's top level.
RESOURCE_BUNDLE = GitHubBarNotifier_GitHubBarNotifier.bundle
# Ad-hoc ("-") re-derives the code identity from the binary hash on every
# rebuild, which invalidates Keychain ACLs and re-prompts for PAT access.
# Set to a stable local code-signing identity (Keychain Access > Certificate
# Assistant > Create a Certificate > Code Signing) to stop the re-prompting.
SIGN_ID    = -

.PHONY: all build bundle run open clean

all: bundle

build:
	swift build -c $(CONFIG)

bundle: build
	rm -rf "$(BUNDLE)"
	mkdir -p "$(BUNDLE)/Contents/MacOS"
	mkdir -p "$(BUNDLE)/Contents/Resources"
	cp "$(BIN_SRC)" "$(BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cp "$(PLIST_SRC)" "$(BUNDLE)/Contents/Info.plist"
	cp -R ".build/$(CONFIG)/$(RESOURCE_BUNDLE)" "$(BUNDLE)/Contents/Resources/$(RESOURCE_BUNDLE)"
	codesign --force --sign "$(SIGN_ID)" --timestamp=none "$(BUNDLE)"

run: bundle
	open "$(BUNDLE)"

# Run without bundling; notifications may not deliver in this mode.
dev:
	swift run

clean:
	rm -rf .build $(BUILD_DIR)
