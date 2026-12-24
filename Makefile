IMAGE    ?= ghcr.io/sorend/research-agent
VERSION  ?= dev
PLATFORM ?= linux/amd64
PLATFORMS ?= linux/amd64,linux/arm64

.PHONY: build build-arm64 smoke multi clean

build: ## Build for the host architecture
	docker build -t $(IMAGE):$(VERSION) .

build-arm64: ## Build the arm64 variant (loadable, for testing under emulation or on an arm64 node)
	docker buildx build --platform linux/arm64 -t $(IMAGE):arm64-test --load .

smoke: build ## Run in-container smoke checks as the agent user
	docker run --rm -v $(CURDIR)/tests:/tests:ro $(IMAGE):$(VERSION) bash /tests/smoke.sh

multi: ## Build and push multi-arch image; set VERSION explicitly, e.g. make multi VERSION=0.1.0
	@test "$(VERSION)" != "dev" || { echo "ERROR: set VERSION, e.g. make multi VERSION=0.1.0"; exit 1; }
	docker buildx build --platform $(PLATFORMS) -t $(IMAGE):$(VERSION) -t $(IMAGE):latest --push .

clean:
	-docker image rm -f $(IMAGE):$(VERSION) $(IMAGE):arm64-test
