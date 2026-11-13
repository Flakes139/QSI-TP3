// Gráfico de Gantt da proposta (Fase 1).
// Gerar a imagem usada em proposta.typ:
//   typst compile docs/img/gantt.typ docs/img/gantt.png --ppi 300

#set page(width: 17cm, height: auto, margin: 3mm, fill: white)
#set text(lang: "pt", region: "pt", size: 8.5pt)

#let semanas = 7
#let atual = 3 // semana da entrega da proposta

#let c-feito = rgb("#9aa1ab")
#let c-impl = rgb("#3b6ea8")
#let c-teste = rgb("#4f9a5b")
#let c-anal = rgb("#d98a2b")
#let c-entrega = rgb("#c0392b")
#let c-fase = rgb("#eef1f5")
#let c-atual = rgb("#fff4d6")

// (tipo, texto, início, fim, cor)  tipo: "fase" | "tarefa" | "marco"
#let linhas = (
  ("fase", "Fase 1 — Ambiente e planeamento"),
  ("tarefa", "Instalação do CORE e topologia", 1, 2, c-feito),
  ("tarefa", "Validação da conectividade", 2, 2, c-feito),
  ("marco", "Entrega da proposta", 3, 3, c-entrega),
  ("fase", "Fase 2 — Implementação das VNFs"),
  ("tarefa", "Scripts de tráfego e baseline (A)", 3, 3, c-impl),
  ("tarefa", "VNF Firewall (R1)", 3, 3, c-impl),
  ("tarefa", "VNF Classifier (R2)", 3, 4, c-impl),
  ("tarefa", "VNF Policer e escalonamento (R3)", 3, 4, c-impl),
  ("tarefa", "VNF Monitor (R4)", 4, 4, c-impl),
  ("tarefa", "Orquestração e testes isolados (B)", 4, 4, c-teste),
  ("fase", "Fase 3 — Integração, teste e otimização"),
  ("tarefa", "Integração da cadeia completa (C)", 5, 5, c-teste),
  ("marco", "Entrega do relatório de progresso", 5, 5, c-entrega),
  ("tarefa", "Cenários de stress (netem, falhas)", 5, 6, c-teste),
  ("tarefa", "Otimização de parâmetros", 6, 6, c-anal),
  ("fase", "Fase 4 — Análise e relatório"),
  ("tarefa", "Experiências finais e análise", 6, 7, c-anal),
  ("tarefa", "Relatório final e vídeo", 7, 7, c-anal),
  ("marco", "Entrega final", 7, 7, c-entrega),
)

#let barra(cor) = box(width: 100%, height: 9pt, radius: 2pt, fill: cor)
#let marco(cor) = text(fill: cor, size: 11pt)[◆]

#let celulas = ()
#for l in linhas {
  if l.at(0) == "fase" {
    celulas.push(grid.cell(colspan: semanas + 1, fill: c-fase, inset: (x: 5pt, y: 4pt))[*#l.at(1)*])
  } else {
    let (tipo, nome, ini, fim, cor) = l
    celulas.push(pad(left: 8pt, nome))
    for s in range(1, ini) { celulas.push([]) }
    let conteudo = if tipo == "marco" { marco(cor) } else { barra(cor) }
    celulas.push(grid.cell(colspan: fim - ini + 1, align(center + horizon, conteudo)))
    for s in range(fim + 1, semanas + 1) { celulas.push([]) }
  }
}

#grid(
  columns: (5.6cm,) + (1fr,) * semanas,
  inset: (x: 3pt, y: 3.5pt),
  align: horizon,
  fill: (x, y) => if x == atual and y == 0 { c-atual },
  stroke: (x, y) => (
    left: if x > 0 { 0.4pt + luma(210) },
    bottom: if y == 0 { 0.8pt + luma(90) } else { 0.3pt + luma(230) },
  ),
  grid.cell(align: left)[*Tarefa*],
  ..range(1, semanas + 1).map(s => grid.cell(align: center)[*S#s*]),
  ..celulas,
)

#v(4pt)
#let item(cor, txt) = box[#box(width: 14pt, height: 7pt, radius: 1.5pt, fill: cor) #h(2pt) #txt]
#align(center, text(size: 7.5pt)[
  #item(c-feito)[Concluído]
  #h(10pt) #item(c-impl)[Implementação]
  #h(10pt) #item(c-teste)[Integração e testes]
  #h(10pt) #item(c-anal)[Otimização e análise]
  #h(10pt) #text(fill: c-entrega)[◆] Entrega
  #h(10pt) #box(width: 14pt, height: 7pt, fill: c-atual, stroke: 0.4pt + luma(200)) Semana atual
])
