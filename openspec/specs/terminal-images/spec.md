# terminal-images Specification

## Purpose

How wooloo shows images that programs draw in herdr-core terminal panes with the kitty graphics protocol.

## Requirements

### Requirement: Kitty Unicode placeholder images
Wooloo SHALL draw images a program places in a herdr-core pane with kitty Unicode placeholders where the placeholder cells are, and SHALL NOT draw the placeholder characters.
#### Scenario: An image placed with placeholders
- **WHEN** a program transmits an image with a virtual placement (`U=1`) and writes U+10EEEE placeholder cells for it
- **THEN** the pane shows the image over those cells, below the text, and the cells show no glyph.
#### Scenario: Colours of placeholder cells
- **WHEN** a placeholder cell carries the foreground colour that encodes its image id
- **THEN** that colour does not show as text, and the cell keeps its width.
