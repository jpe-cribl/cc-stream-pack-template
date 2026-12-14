# validator-selftest

Minimal valid pack that `tests/validator-selftest.sh` mutates into
deliberately broken cases.

## What's in the box

One route, one pipeline, one sample event.

## Installation

Scaffolded packs install their test deps with `make install`.

## After scaffolding

Replace the demo pipeline and fixtures with real ones.

## Usage

Run `make validate` before opening a pull request.

## Validation

`make validate` checks pack structure, secrets, and the packed artifact.

## Releases

Merge the release-please pull request to publish a version.

## Documentation

See the docs/ folder in the template repository.

## Contributing

Conventional commits required.

## License

Apache-2.0.
