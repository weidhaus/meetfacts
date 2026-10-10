.PHONY: lint test icon

lint:
	swiftlint lint --strict --quiet

test:
	scripts/lib/identity.sh --selftest
	gtimeout 300 swift run -c release meetfacts selftest

# Branding/: the icon, the SVGs and the board, drawn from the app's own
# BrandMark.swift (Branding/brand.md).
icon:
	mkdir -p .build
	swiftc -O -parse-as-library scripts/make-icon.swift Sources/meetfacts/UI/BrandMark.swift -o .build/make-icon
	.build/make-icon Branding
