// Formato LNCS (Springer Lecture Notes in Computer Science) em Typst, sem pacotes externos.
// Segue o llncs.cls: mancha de texto 122 x 193 mm, Computer Modern 10 pt, títulos numerados
// "1 Título" (12 pt) e "1.1 Título" (10 pt), resumo a 9 pt, legendas "Fig. 1." / "Tabela 1." a 9 pt.

#let lncs(
  titulo: none,
  titulo-curto: none,
  autores: (),
  instituicao: none,
  resumo: none,
  palavras-chave: (),
  corpo,
) = {
  set document(title: titulo, author: autores.map(a => a.nome))
  set page(
    paper: "a4",
    margin: (x: 44mm, top: 47mm, bottom: 57mm),
    header-ascent: 30%,
    header: context {
      let p = counter(page).get().first()
      if p > 1 {
        set text(size: 9pt)
        if calc.even(p) [#p #h(1fr) #autores.map(a => a.nome).join(", ")]
        else [#titulo-curto #h(1fr) #p]
      }
    },
  )
  set text(font: "New Computer Modern", size: 10pt, lang: "pt", region: "pt")
  set par(justify: true, leading: 0.55em, spacing: 0.55em, first-line-indent: 15pt)

  // títulos
  set heading(numbering: "1.1")
  show heading: set text(weight: "bold")
  show heading.where(level: 1): it => {
    set text(size: 12pt)
    block(above: 1.6em, below: 1em, {
      if it.numbering != none { counter(heading).display(it.numbering); h(1em) }
      it.body
    })
  }
  show heading.where(level: 2): it => {
    set text(size: 10pt)
    block(above: 1.4em, below: 0.9em, {
      if it.numbering != none { counter(heading).display(it.numbering); h(1em) }
      it.body
    })
  }

  // figuras e tabelas: "Fig. 1." e "Tabela 1." a negrito, legenda a 9 pt
  show figure.where(kind: image): set figure(supplement: [Fig.])
  show figure.where(kind: table): set figure(supplement: [Tabela])
  show figure.where(kind: table): set figure.caption(position: top)
  show figure.caption: it => {
    set text(size: 9pt)
    set par(first-line-indent: 0pt)
    [*#it.supplement #context it.counter.display(it.numbering).* #it.body]
  }
  set figure(placement: auto)
  show figure: set block(above: 1.2em, below: 1.2em)
  show table: set text(size: 8pt)
  show table: it => { show raw: set text(size: 7pt); it }
  show table: set par(justify: false, first-line-indent: 0pt)
  set table(align: left + horizon, stroke: 0.4pt + luma(150), inset: 2.5pt)
  set table.hline(stroke: 0.4pt)

  // código e listas
  show raw: set text(font: "DejaVu Sans Mono")
  show raw.where(block: true): set text(size: 6.5pt)
  show raw.where(block: true): it => block(width: 100%, inset: (x: 4pt, y: 4pt), fill: luma(246),
    stroke: 0.4pt + luma(200), it)
  show raw.where(block: false): set text(size: 8.5pt)
  set list(indent: 0.6em)
  set enum(indent: 0.6em)
  show regex("Mbit/s|kbit/s|pacotes/s|pkt/s"): it => box(it)

  // cabeçalho do artigo
  align(center)[
    #v(-0.5em)
    #text(size: 14pt, weight: "bold", titulo)
    #v(1.2em)
    #text(size: 10pt, autores.map(a => a.nome).join(", ", last: " e "))
    #v(0.6em)
    #text(size: 9pt, instituicao)
    #v(0.4em)
    #text(size: 9pt, autores.map(a => a.numero).join(", "))
  ]
  v(1.4em)
  block(inset: (x: 25pt))[
    #set text(size: 9pt)
    #set par(first-line-indent: 0pt)
    *Resumo.* #resumo
    #v(0.5em)
    *Palavras-chave:* #palavras-chave.join(" · ")
  ]
  v(0.8em)

  corpo
}

// Referências no estilo LNCS: "1. Autor: Título. ..." a 9 pt.
#let referencias(lista) = {
  heading(numbering: none)[Referências]
  set text(size: 9pt)
  set par(justify: true, first-line-indent: 0pt, leading: 0.5em)
  enum(numbering: "1.", spacing: 0.55em, indent: 0pt, body-indent: 0.6em, ..lista)
}
