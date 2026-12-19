.PHONY: build test preview
build:
	./Scripts/build.sh
test:
	./Scripts/test.sh
preview:
	./Scripts/preview.sh

.PHONY: benchmark
benchmark:
	./Scripts/benchmark.sh
