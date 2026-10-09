.PHONY: lint test

lint:
	swiftlint lint --strict --quiet

test: lint
	swift run -c release quill selftest
	scripts/lib/identity.sh --selftest
