# merma.nvim demo

Put the cursor anywhere inside a block and press `<leader>mm` (or `:Merma`).

```mermaid
flowchart TD
    A[Open markdown] --> B{Mermaid block?}
    B -->|yes| C[leader m m]
    C --> D[Float with diagram]
    D -->|h j k l| E[Pan]
    D -->|+ / -| F[Zoom]
    D -->|n / N| G[Next / previous diagram]
    B -->|no| H[Keep reading]
```

Some prose between diagrams.

```mermaid
sequenceDiagram
    participant N as Neovim
    participant R as Renderer (node)
    participant C as Headless Chromium
    N->>R: render(code)
    R->>C: mermaid.render()
    C-->>R: SVG (kept in page)
    N->>R: shot(view)
    R->>C: Page.captureScreenshot
    C-->>R: PNG
    R-->>N: path
    N->>N: kitty graphics placeholder
```

- A list with an indented block:

  ```mermaid
  pie title Time spent
      "Reading docs" : 40
      "Copying to browser" : 50
      "Thinking" : 10
  ```

~~~mermaid
stateDiagram-v2
    [*] --> Closed
    Closed --> Open: leader m m
    Open --> Open: hjkl / +-
    Open --> Closed: q
~~~

```lua
-- not mermaid
print("hello")
```

```mermaid
classDiagram
    class Block {
      +string code
      +int start
      +int stop
    }
    class Renderer {
      +render(code)
      +shot(view)
    }
    Renderer --> Block
```
