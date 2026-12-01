module github.com/rivt-ai/go-inference-router/examples/embedded-router

go 1.26.0

toolchain go1.26.11

require (
	github.com/rivt-ai/go-inference-router v0.9.1
	github.com/rivt-ai/go-inference-router/router v0.0.0
)

require golang.org/x/mod v0.42.0 // indirect

replace github.com/rivt-ai/go-inference-router => ../..

replace github.com/rivt-ai/go-inference-router/router => ../../router
