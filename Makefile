SHELL_FILES := bin/relay install.sh $(wildcard lib/*.sh lib/cmd/*.sh)

.PHONY: check lint test

check: lint test

lint:
	shellcheck -x -S style $(SHELL_FILES)

test:
	bats tests/
