VERSION := v0.6.0
ARCHIVE := libmpv-xcframeworks_$(VERSION)_ios-universal-video-full
SHA256 := 652047297624170bfd172ef25a99e49603c032d189a1761335edcb36db55b7ee
URL := https://github.com/media-kit/libmpv-darwin-build/releases/download/$(VERSION)/$(ARCHIVE).tar.gz

Frameworks/.full-$(SHA256): Makefile
	@set -eu; stage=$$(mktemp -d .mpv.XXXXXX); trap 'rm -rf "$$stage"' EXIT; \
	curl --fail --location --retry 3 --output "$$stage/archive" "$(URL)"; \
	echo "$(SHA256)  $$stage/archive" | shasum -a 256 -c -; \
	tar -xzf "$$stage/archive" -C "$$stage"; \
	dir="$$stage/$(ARCHIVE)"; mkdir -p "$$dir/.symlinks/mpv"; \
	ln -s ../../Mpv.xcframework/ios-arm64 "$$dir/.symlinks/mpv/ios"; \
	ln -s ../../Mpv.xcframework/ios-arm64_x86_64-simulator "$$dir/.symlinks/mpv/ios-simulator"; \
	touch "$$dir/$(@F)"; \
	if test -d Frameworks; then mv Frameworks "$$stage/old"; fi; \
	mv "$$dir" Frameworks
