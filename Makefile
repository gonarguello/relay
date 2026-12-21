SHELL_FILES := $(wildcard bin/*) install.sh get.sh $(wildcard lib/*.sh lib/cmd/*.sh agents/*.sh)

.PHONY: check lint test

check: lint test

lint:
	shellcheck -x -S style $(SHELL_FILES)

test:
	bats tests/
