# Spec Delta

## Purpose

Defines the supported PC Receiver that accepts PocketKeys input from an iPhone, including its operating-system scope, protocol compatibility, and treatment of retired workflows and stored data.

## ADDED Requirements

### Requirement: Supported PC Receiver
The project SHALL provide the Rust desktop application as its supported PC Receiver on macOS and Windows. Its user-facing installation and launch instructions SHALL use that application.

#### Scenario: Supported desktop launch
- **WHEN** a user follows the current PC installation instructions on macOS or Windows
- **THEN** they obtain and launch the Rust Receiver application without installing the retired Python Receiver

#### Scenario: Linux request
- **WHEN** a user consults the current supported-platform guidance for Linux
- **THEN** the guidance states that no supported Linux PC Receiver is supplied by this change

### Requirement: Ordinary iPhone input compatibility
The Receiver SHALL retain protocol-2 ordinary text, command, key-combination, and capability-gated pointer handling with application ACK semantics. A failed or indeterminate text send SHALL not be presented as confirmed success.

#### Scenario: Confirmed text send
- **WHEN** a compatible iPhone sends a valid text operation and the PC input action completes
- **THEN** the Receiver returns a success ACK for that operation

#### Scenario: Input failure
- **WHEN** a text operation cannot be completed
- **THEN** the Receiver returns a failure result where a reply is possible and does not report confirmed success

#### Scenario: Optional pointer feature
- **WHEN** the iPhone and Receiver negotiate pointer support
- **THEN** supported pointer operations are accepted under protocol 2

### Requirement: Retired PC workflows are explicit
The supported Receiver SHALL NOT advertise PC study/evaluation capabilities or present the retired Python CLI, Tkinter GUI, or Linux/X11 Receiver as supported product paths.

#### Scenario: Study request
- **WHEN** a connected iPhone requests a PC study operation from the Rust Receiver
- **THEN** the operation is rejected as unsupported rather than interpreted as ordinary input

#### Scenario: Current help and documentation
- **WHEN** a user reads current PC setup or usage guidance
- **THEN** it identifies the Rust app and clearly describes the removed Python-only workflows

### Requirement: Existing data remains intact
Removing the Python implementation from the repository SHALL NOT delete or rewrite installed Python Receiver data or iPhone study records. The Rust Receiver SHALL NOT claim to import or resume Python PC study state.

#### Scenario: Repository migration
- **WHEN** this source change is applied on a machine with previous Receiver data
- **THEN** the data remains at its existing location and no automatic migration or deletion runs

#### Scenario: Existing iPhone study record
- **WHEN** an iPhone holds a record created before this change
- **THEN** the repository cleanup does not erase or transform that record
