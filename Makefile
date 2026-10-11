.PHONY: lint test icon

lint:
	swiftlint lint --strict --quiet

test:
	# WEI-334: the oMLX redirect checks are evidence about Foundation's
	# behaviour, not only about this code, so the log has to say which
	# macOS and which compiler produced it.
	sw_vers
	swift --version
	scripts/lib/identity.sh --selftest
	gtimeout 300 swift run -c release meetfacts selftest

# Branding/: the icon, the SVGs and the board, drawn from the app's own
# BrandMark.swift (Branding/brand.md).
icon:
	mkdir -p .build
	swiftc -O -parse-as-library scripts/make-icon.swift Sources/meetfacts/UI/BrandMark.swift -o .build/make-icon
	.build/make-icon Branding
