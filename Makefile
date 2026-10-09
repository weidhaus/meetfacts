.PHONY: lint test

lint:
	swiftlint lint --strict --quiet

test:
	scripts/lib/identity.sh --selftest
	gtimeout 300 swift run -c release meetfacts selftest
