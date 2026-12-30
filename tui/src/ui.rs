// ABOUTME: Renders the session table, header, footer, and modal dialogs using Ratatui widgets
// ABOUTME: Handles layout splitting, column sizing, sort indicators, and search input display

use ratatui::buffer::Buffer;
use ratatui::layout::{Constraint, Layout, Margin, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{
    Block, Borders, Cell, Clear, HighlightSpacing, Paragraph, Row, Table, TableState, Wrap,
};
use ratatui::Frame;
use unicode_width::UnicodeWidthStr;

use ratatui::layout::Alignment;

use crate::app::{
    App, DeleteConfirm, DeleteTargets, FeatureRow, FlashKind, Focus, Mode, NotesFocus, Reveal, SecretsList,
    SortColumn, SortDirection, StatusLevel,
};
use crate::session::DeleteWarning;
use crate::theme::{self, Palette};
use crate::untracked;

const PREVIEW_MIN_WIDTH: u16 = 120;

/// Minimum width for the stacked layout: below this the three full-width panes
/// and the table's columns are too cramped, so a narrow window falls back to the
/// table alone.
const STACK_MIN_WIDTH: u16 = 40;

/// Minimum height for the stacked layout, measured against the content pane —
/// the terminal height minus the masthead's 2 rows and the footer's 1 row.
/// The three panes take 50/30/20 of that pane, and the To-Do pane needs 5 rows
/// (two borders, the input, its rule, and one task). 20% of 23 is the first
/// height that clears that floor.
const STACK_MIN_HEIGHT: u16 = 23;

/// How the main content area is divided among the session table and the
/// preview/notes detail panes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PaneLayout {
    /// Just the session table, full width — the detail panes are hidden.
    TableOnly,
    /// Table on the left, preview stacked over notes on the right (landscape).
    SideBySide,
    /// Table, preview, then notes stacked top-to-bottom (portrait).
    Stacked,
}

/// Pick the pane layout for `area`. When the detail panes are on, a wide window
/// that reads as wider than tall sets them beside the table; otherwise they
/// stack above one another as long as the area clears both floors; anything
/// smaller shows the table alone.
///
/// Terminal cells are roughly twice as tall as they are wide, so "visually
/// taller than wide" is `2 * height > width`, not a raw row-vs-column compare.
/// A portrait window never sits the panes beside the table even when it is wide
/// enough to: vertical space is the more useful axis for them.
fn choose_layout(area: Rect, show_preview: bool) -> PaneLayout {
    if !show_preview {
        return PaneLayout::TableOnly;
    }
    let portrait = 2 * area.height as u32 > area.width as u32;
    if !portrait && area.width >= PREVIEW_MIN_WIDTH {
        PaneLayout::SideBySide
    } else if area.width >= STACK_MIN_WIDTH && area.height >= STACK_MIN_HEIGHT {
        PaneLayout::Stacked
    } else {
        PaneLayout::TableOnly
    }
}

/// Blank cells between table columns. Structure is carried by alignment,
/// section dividers, and the header rule — not by vertical divider glyphs.
pub const COL_SPACING: u16 = 2;
/// Width reserved at the left of each row for the selection accent bar ("▌ ").
pub const SELECT_WIDTH: u16 = 2;
/// The selection accent-bar glyph. Set as the row highlight symbol and located
/// again post-render to shimmer it — kept here so the two sites can't drift.
const SELECT_BAR: &str = "\u{258c}";

/// Two-phase liveness blink for the gutter lock square: base teal on the
/// first half of the period, a lightened teal on the second. `blinking`
/// follows the animation heartbeat, so an idle picker freezes on steady
/// teal instead of pulsing unattended.
fn lock_square_color(p: theme::Palette, blinking: bool, now_ms: u128) -> Color {
    const PERIOD_MS: u128 = 2400;
    if blinking && (now_ms % PERIOD_MS) >= PERIOD_MS / 2 {
        let (r, g, b) = theme::lerp_rgb(theme::rgb_of(p.teal), (255, 255, 255), 0.45);
        Color::Rgb(r, g, b)
    } else {
        p.teal
    }
}

/// Truncate a string to fit within max_width, respecting UTF-8 char boundaries.
fn truncate_str(s: &str, max_width: usize) -> String {
    if s.len() <= max_width {
        return s.to_string();
    }
    // Find the last char boundary at or before max_width - 3 (room for "...")
    let end = s
        .char_indices()
        .map(|(i, _)| i)
        .take_while(|&i| i <= max_width.saturating_sub(3))
        .last()
        .unwrap_or(0);
    format!("{}...", &s[..end])
}

/// Most rows the to-do input (or an in-place edit) may grow to before it
/// scrolls vertically to follow the cursor.
const MAX_INPUT_ROWS: usize = 4;

/// Display-width-aware word wrap: byte ranges of `s` split into lines no wider
/// than `width` columns. Breaks at the last space on the line when one exists
/// (the space itself is swallowed), hard-breaks runs longer than a line, and
/// never splits a char. Always returns at least one (possibly empty) range.
fn wrap_cols_ranges(s: &str, width: usize) -> Vec<(usize, usize)> {
    use unicode_width::UnicodeWidthChar;
    if width == 0 {
        return vec![(0, s.len())];
    }
    let mut lines = Vec::new();
    let mut start = 0usize;
    let mut used = 0usize;
    let mut last_space: Option<usize> = None;
    for (i, ch) in s.char_indices() {
        let cw = UnicodeWidthChar::width(ch).unwrap_or(0);
        if used + cw > width && used > 0 {
            if let Some(sp) = last_space {
                lines.push((start, sp));
                start = sp + 1; // the break swallows the space
                used = s[start..i].width();
            } else {
                lines.push((start, i));
                start = i;
                used = 0;
            }
            last_space = None;
        }
        if ch == ' ' {
            last_space = Some(i);
        }
        used += cw;
    }
    lines.push((start, s.len()));
    lines
}

/// Wrapped rows for an editable field: character wrap at `width` columns with
/// the block cursor placed at `cursor` (a byte offset on a char boundary). At
/// most `max_rows` rows come back, scrolled so the cursor's row is included.
fn cursor_wrap_spans(
    text: &str,
    cursor: usize,
    width: usize,
    max_rows: usize,
    text_style: Style,
    cursor_style: Style,
) -> Vec<Vec<Span<'static>>> {
    let ranges = wrap_cols_ranges(text, width);
    // First row whose range covers the cursor inclusively; a cursor sitting on
    // a swallowed break-space renders at that row's end.
    let cursor_row = ranges
        .iter()
        .position(|&(s, e)| cursor >= s && cursor <= e)
        .unwrap_or(ranges.len() - 1);
    let first = (cursor_row + 1).saturating_sub(max_rows);
    ranges
        .iter()
        .enumerate()
        .skip(first)
        .take(max_rows)
        .map(|(row, &(s, e))| {
            if row == cursor_row {
                let cur = cursor.clamp(s, e);
                vec![
                    Span::styled(text[s..cur].to_string(), text_style),
                    Span::styled("\u{2588}".to_string(), cursor_style),
                    Span::styled(text[cur..e].to_string(), text_style),
                ]
            } else {
                vec![Span::styled(text[s..e].to_string(), text_style)]
            }
        })
        .collect()
}

/// A readiness record's STATE cell: `_feature_state_sentence`'s table
/// (lib/30-worktree.sh), which a test runs against this copy, in its colour.
fn feature_state_cell(f: &FeatureRow, p: Palette) -> (String, Color) {
    match f.state.as_str() {
        "ready" if f.ahead == 0 => ("no commits".to_string(), p.faint),
        "ready" => (f.state.clone(), p.ink),
        "merged" => (f.state.clone(), p.faint),
        "staged" => ("retire staged".to_string(), p.amber),
        "untracked" => (format!("{} untracked", plural(f.untracked, "file")), p.amber),
        "locked" => (format!("{} session is live", f.lock), p.amber),
        "dirty" => ("uncommitted changes".to_string(), p.amber),
        "base-dirty" => ("base has uncommitted changes".to_string(), p.amber),
        "vault-locked" => ("base vault is locked".to_string(), p.amber),
        other => (other.to_string(), p.amber),
    }
}

/// "1 file", "2 files". Counts reach the merge screen from git, so one is an
/// ordinary value rather than an edge case.
fn plural(n: u32, noun: &str) -> String {
    if n == 1 {
        format!("{n} {noun}")
    } else {
        format!("{n} {noun}s")
    }
}

/// 4-segment queue-depth meter: 0→empty, 1→1, 2-3→2, 4-5→3, 6+→4 filled.
fn qbar(n: u32) -> String {
    let f = match n {
        0 => 0,
        1 => 1,
        2..=3 => 2,
        4..=5 => 3,
        _ => 4,
    };
    (0..4).map(|i| if i < f { '\u{25b0}' } else { '\u{25b1}' }).collect()
}

pub fn render(app: &mut App, frame: &mut Frame) {
    let p = app.theme;

    // Paint the canvas so light themes composite over paper instead of the
    // terminal's own background. Dark uses Color::Reset — a deliberate no-op that
    // keeps the terminal's native background, transparency, and images intact.
    frame.render_widget(
        Block::default().style(Style::default().bg(p.base_bg)),
        frame.area(),
    );

    let chunks = Layout::vertical([
        Constraint::Length(2), // masthead: brand row + gradient rule
        Constraint::Min(5),
        Constraint::Length(1),
    ])
    .split(frame.area());

    render_masthead(app, frame, chunks[0]);

    if app.mode == Mode::Merge {
        render_merge(app, frame, chunks[1]);
    } else {
        match choose_layout(chunks[1], app.show_preview) {
            PaneLayout::SideBySide => {
                app.request_preview();
                let cols = Layout::horizontal([Constraint::Percentage(45), Constraint::Percentage(55)])
                    .split(chunks[1]);
                render_table(app, frame, cols[0], true);
                let right_rows =
                    Layout::vertical([Constraint::Percentage(55), Constraint::Percentage(45)])
                        .split(cols[1]);
                render_preview_pane(app, frame, right_rows[0]);
                render_notes_pane(app, frame, right_rows[1]);
            }
            PaneLayout::Stacked => {
                app.request_preview();
                let rows = Layout::vertical([
                    Constraint::Percentage(25),
                    Constraint::Percentage(45),
                    Constraint::Percentage(30),
                ])
                .split(chunks[1]);
                render_table(app, frame, rows[0], true);
                render_preview_pane(app, frame, rows[1]);
                render_notes_pane(app, frame, rows[2]);
            }
            PaneLayout::TableOnly => {
                app.notes_pane_hidden();
                render_table(app, frame, chunks[1], false);
            }
        }
    }

    match &app.mode {
        Mode::Search => render_search_bar(app, frame, chunks[2]),
        _ => render_footer(app, frame, chunks[2]),
    }

    // Overlay dialogs on top
    match &app.mode {
        Mode::SessionMenu => render_session_menu(app, frame),
        Mode::ConfirmDelete(confirm) => match &confirm.targets {
            DeleteTargets::One(name) => render_confirm_delete(app, confirm, name, frame),
            DeleteTargets::Marked(names) => render_confirm_batch_delete(app, confirm, names, frame),
        },
        Mode::ConfirmForceOpen => render_confirm_force_open(app, frame),
        Mode::ConfirmRotate => render_confirm_rotate(app, frame),
        Mode::Rename => render_rename_dialog(app, frame),
        Mode::CreateSession => render_create_dialog(app, frame),
        Mode::Secrets { list, revealed } => render_secrets_popup(app, list, revealed.as_ref(), frame),
        Mode::CommandOutput { text, .. } => {
            render_command_output(text, p, frame);
            app.command_output_painted();
        }
        Mode::Changelog => render_changelog(app, frame),
        Mode::Legend => render_legend(app, frame),
        _ => {}
    }
}

/// B′ masthead: brand, prominent counts, explicit sort readout, and a
/// full-width HERO gradient rule beneath.
fn render_masthead(app: &App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    if area.height < 2 {
        return;
    }
    let live = app.sessions.iter().filter(|s| s.liveness.is_live()).count();
    let archived = app.sessions.iter().filter(|s| s.archived).count();
    let dir = match app.sort_dir {
        SortDirection::Asc => "\u{25b2}",
        SortDirection::Desc => "\u{25bc}",
    };
    let mut spans = vec![
        Span::styled("\u{258c} ", Style::default().fg(p.rail[0])),
        Span::styled("cs-tui", Style::default().fg(p.rust).add_modifier(Modifier::BOLD)),
        Span::styled(
            format!("  {} sessions", app.sessions.len()),
            Style::default().fg(p.ink).add_modifier(Modifier::BOLD),
        ),
        Span::styled(
            format!("  \u{b7}  {} live", live),
            Style::default().fg(if live > 0 { p.teal } else { p.mut_ }),
        ),
    ];
    if archived > 0 {
        spans.push(Span::styled(
            format!("  \u{b7}  {} archived", archived),
            Style::default().fg(p.faint),
        ));
    }
    spans.push(Span::styled(
        format!("  \u{b7}  sorted by {} {}", sort_label(app.sort_col), dir),
        Style::default().fg(p.mut_),
    ));
    let line = Line::from(spans);
    frame.render_widget(Paragraph::new(line), Rect { height: 1, ..area });

    let stops: Vec<(u8, u8, u8)> = p.hero.iter().map(|c| theme::rgb_of(*c)).collect();
    let buf = frame.buffer_mut();
    for i in 0..area.width {
        let (r, g, b) = theme::ramp(&stops, area.width, i);
        if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(area.x + i, area.y + 1)) {
            cell.set_char('\u{2501}');
            cell.set_fg(ratatui::style::Color::Rgb(r, g, b));
        }
    }
}

fn sort_label(col: SortColumn) -> &'static str {
    match col {
        SortColumn::Name => "session",
        SortColumn::Created => "created",
        SortColumn::Modified => "age",
        SortColumn::Secrets => "secrets",
        SortColumn::Todo => "queue",
        SortColumn::Github => "github",
    }
}

fn render_table(app: &mut App, frame: &mut Frame, area: Rect, preview_open: bool) {
    let p = app.theme;

    app.table_area = area;

    let show_secrets = app.has_secrets();
    let show_todos = app.has_todos();
    // Hide Github column when preview pane is open (it's shown in the preview)
    let show_github = app.has_git_sessions() && !preview_open;

    // Track which sort columns are visible (for mouse click-to-sort)
    let mut visible_cols = vec![SortColumn::Name, SortColumn::Created, SortColumn::Modified];
    if show_secrets { visible_cols.push(SortColumn::Secrets); }
    if show_todos { visible_cols.push(SortColumn::Todo); }
    if show_github { visible_cols.push(SortColumn::Github); }
    app.visible_sort_columns = visible_cols;

    let mut widths: Vec<Constraint> = vec![
        Constraint::Min(20),    // Session
        Constraint::Length(10), // Created (date)
        Constraint::Length(6),  // Age (relative)
    ];
    if show_secrets { widths.push(Constraint::Length(9)); }
    if show_todos { widths.push(Constraint::Length(7)); }
    if show_github { widths.push(Constraint::Min(15)); }

    // Resolve column geometry with ratatui's own solver so mouse hit-testing
    // never drifts from where the Table actually draws. (Drift between a
    // hand-rolled approximation and the real layout is what made the old
    // dividers slice through cells.) The Table reserves SELECT_WIDTH at the left
    // for the selection symbol, then lays the columns out across the remainder.
    let inner = area; // no border insets — the table is borderless
    let cols_area = Rect {
        x: inner.x + SELECT_WIDTH,
        width: inner.width.saturating_sub(SELECT_WIDTH),
        ..inner
    };
    let col_rects = Layout::horizontal(widths.clone())
        .spacing(COL_SPACING)
        .split(cols_area);
    app.column_widths = col_rects.iter().map(|r| r.width).collect();

    let sort_indicator = |col: SortColumn| -> &'static str {
        if app.sort_col != col {
            return "";
        }
        match app.sort_dir {
            SortDirection::Asc => " \u{25b2}",
            SortDirection::Desc => " \u{25bc}",
        }
    };

    // Label span styled MUT bold; sort indicator (when this is the active
    // sort column) styled RUST as its own span, so only the arrow picks up
    // the accent color.
    let header_spans = |label: &'static str, col: SortColumn| -> Vec<Span<'static>> {
        let mut spans = vec![Span::styled(
            label,
            Style::default().fg(p.mut_).add_modifier(Modifier::BOLD),
        )];
        let indicator = sort_indicator(col);
        if !indicator.is_empty() {
            spans.push(Span::styled(indicator, Style::default().fg(p.rust)));
        }
        spans
    };
    let header_cell = |label: &'static str, col: SortColumn| -> Cell<'static> {
        Cell::from(Line::from(header_spans(label, col)))
    };

    // Inline symbol legend in the SESSION column's free width (wide headers
    // only): the glyphs the rows actually use, keyed where the symbols live.
    // A fixed gap after the label keeps it beside SESSION, reading as
    // annotation rather than a column of its own. Labels are compact — the
    // SESSION column is ~50 cols once the preview pane takes its 55% share —
    // and the `?` overlay carries the long-form wording. The archived entry
    // is the word itself in the dim colour: archived rows have no gutter
    // glyph to advertise, they just dim.
    let session_cell = || -> Cell<'static> {
        let mut spans = header_spans("SESSION", SortColumn::Name);
        let mut legend = vec![
            Span::styled("\u{25cf}", Style::default().fg(p.green)),
            Span::raw(" "),
            Span::styled("activity", Style::default().fg(p.faint)),
            Span::raw("  "),
            Span::styled("\u{25a0}", Style::default().fg(p.teal)),
            Span::raw(" "),
            Span::styled("live", Style::default().fg(p.faint)),
            Span::raw("  "),
            Span::styled("*", Style::default().fg(p.gold).add_modifier(Modifier::BOLD)),
            Span::raw(" "),
            Span::styled("marked", Style::default().fg(p.faint)),
            Span::raw("  "),
            Span::styled("archived", Style::default().fg(p.comment)),
        ];
        let legend_w: usize = legend.iter().map(|s| s.width()).sum();
        let used: usize = spans.iter().map(|s| s.width()).sum();
        let name_col_w = app.column_widths.first().copied().unwrap_or(0) as usize;
        // Render only when the legend keeps clear air on both sides.
        if name_col_w >= used + 3 + legend_w + 1 {
            spans.push(Span::raw("   "));
            spans.append(&mut legend);
        }
        Cell::from(Line::from(spans))
    };

    let mut header_cells = vec![
        session_cell(),
        header_cell("CREATED", SortColumn::Created),
        header_cell("AGE", SortColumn::Modified),
    ];
    if show_secrets {
        header_cells.push(header_cell("SECRETS", SortColumn::Secrets));
    }
    if show_todos {
        header_cells.push(header_cell("QUEUE", SortColumn::Todo));
    }
    if show_github {
        header_cells.push(header_cell("GITHUB", SortColumn::Github));
    }

    let header = Row::new(header_cells).bottom_margin(1);

    // One wall-clock read per frame, shared by every row's recency math and
    // the lock-square blink phase.
    let now = std::time::SystemTime::now();
    let blinking = app.is_animating(app.idle_elapsed());
    let now_ms = now
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);

    // Total drawn height of each row, parallel to `app.filtered`. Captured here —
    // the one place the `1 + extra_height` math lives — so mouse hit-testing can
    // reconstruct exact row spans without duplicating the geometry.
    let mut row_heights: Vec<u16> = Vec::with_capacity(app.filtered.len());

    let rows: Vec<Row> = app
        .filtered
        .iter()
        .enumerate()
        .map(|(row_idx, &i)| {
            let s = &app.sessions[i];
            // Every row here passed the filter, by name or by objective; only
            // a name hit carries highlight indices, so they say nothing about
            // whether the row matched.
            let dimmed = s.archived;

            // Recency heat: green when live, fading to grey when dormant. Computed
            // once and reused for the dot and the Age column.
            let heat = if dimmed { p.comment } else { p.heat_color(s.modified_ts) };

            // Build gutter indicators as colored prefix spans. A locked session
            // shows a filled square in place of the recency dot — the square
            // itself is the lock signal, so no separate lock glyph follows it.
            let mut name_spans: Vec<Span> = Vec::new();
            // Attached worktrees hang off their base with a tree connector,
            // placed before the status marker so the marker stays glued to
            // the name. └─ closes the group; ├─ continues it.
            if app.attached_worktrees.contains(&i) {
                let my_base = crate::session::worktree_parts(&s.name).map(|(b, _)| b);
                let sibling_follows = app
                    .filtered
                    .get(row_idx + 1)
                    .map(|&n| {
                        app.attached_worktrees.contains(&n)
                            && crate::session::worktree_parts(&app.sessions[n].name).map(|(b, _)| b) == my_base
                    })
                    .unwrap_or(false);
                let connector = if sibling_follows { "\u{251c}\u{2500} " } else { "\u{2514}\u{2500} " };
                let rail_color = if dimmed { p.comment } else { p.faint };
                name_spans.push(Span::styled(connector, Style::default().fg(rail_color)));
            }
            if s.liveness.is_live() {
                let sq = if dimmed {
                    p.comment
                } else {
                    lock_square_color(p, blinking, now_ms)
                };
                name_spans.push(Span::styled("\u{25a0} ", Style::default().fg(sq)));
            } else {
                name_spans.push(Span::styled("\u{25cf} ", Style::default().fg(heat)));
            }
            if app.marked_sessions.contains(&s.name) {
                let mark_color = if dimmed { p.comment } else { p.gold };
                name_spans.push(Span::styled(
                    "* ",
                    Style::default().fg(mark_color).add_modifier(Modifier::BOLD),
                ));
            }
            if s.secrets_count > 0 && !show_secrets {
                // Show secrets indicator in gutter only when secrets column is hidden.
                let secrets_color = if dimmed { p.comment } else { p.gold };
                name_spans.push(Span::styled(
                    "\u{25aa} ",
                    Style::default().fg(secrets_color),
                ));
            }
            if s.unread_mail > 0 {
                // Unread cross-session mail (cs -msg): envelope plus a count,
                // glued to the name like the other gutter badges.
                let mail_color = if dimmed { p.comment } else { p.amber };
                name_spans.push(Span::styled(
                    format!("\u{2709}{} ", s.unread_mail),
                    Style::default().fg(mail_color),
                ));
            }

            let name_color = if dimmed {
                p.comment
            } else {
                p.ink
            };

            // Highlight matched characters from fuzzy search
            if let Some(indices) = app.fuzzy_indices.get(&i) {
                let matched_set: std::collections::HashSet<usize> =
                    indices.iter().copied().collect();
                let mut run_start = 0;
                let name = &s.name;
                for (byte_idx, ch) in name.char_indices() {
                    if matched_set.contains(&byte_idx) {
                        // Flush any unmatched run before this char
                        if run_start < byte_idx {
                            name_spans.push(Span::styled(
                                name[run_start..byte_idx].to_string(),
                                Style::default().fg(name_color),
                            ));
                        }
                        name_spans.push(Span::styled(
                            ch.to_string(),
                            Style::default()
                                .fg(name_color)
                                .add_modifier(Modifier::BOLD | Modifier::UNDERLINED),
                        ));
                        run_start = byte_idx + ch.len_utf8();
                    }
                }
                // Flush remaining unmatched chars
                if run_start < name.len() {
                    name_spans.push(Span::styled(
                        name[run_start..].to_string(),
                        Style::default().fg(name_color),
                    ));
                }
            } else if app.attached_worktrees.contains(&i) {
                // Attached under its base: show only the @task part; the
                // connector already carries the indent and the lineage.
                let task = crate::session::worktree_parts(&s.name).map(|(_, t)| t).unwrap_or(&s.name);
                name_spans.push(Span::styled(
                    format!("@{task}"),
                    Style::default().fg(name_color),
                ));
            } else {
                name_spans.push(Span::styled(s.name.clone(), Style::default().fg(name_color)));
            }

            let meta_color = if dimmed {
                p.comment
            } else {
                p.recency_color(s.modified_ts)
            };

            // Build the name cell — may include section header and/or preview lines
            let section_label = app.section_labels.get(row_idx).copied().flatten();
            let is_expanded = app.expanded_session.as_deref() == Some(&s.name);

            // Number of lead lines a section-start row prepends before its own
            // content: 0 for a plain row, 1 for the divider on the first
            // section (flush with the header rule), 2 for the blank spacer plus
            // divider on every later section.
            let section_lead_count: u16 = match section_label {
                Some(_) if row_idx != 0 => 2,
                Some(_) => 1,
                None => 0,
            };

            let mut name_lines: Vec<Line> = Vec::new();

            if let Some(label) = section_label {
                // Section size: rows from this divider up to (not including) the
                // next section's divider, or the end of the filtered list.
                let count = app
                    .section_labels
                    .iter()
                    .enumerate()
                    .skip(row_idx + 1)
                    .find(|(_, l)| l.is_some())
                    .map(|(next, _)| next - row_idx)
                    .unwrap_or(app.section_labels.len() - row_idx);
                if row_idx != 0 {
                    name_lines.push(Line::from(""));
                }
                // Full-width divider: "── <label> · <count> " then dashes to fill
                // the Session column. The line is clipped to the column width by
                // the table, so a generous fixed run reaches the right edge at any
                // terminal size without needing the (not-yet-computed) width here.
                name_lines.push(Line::from(vec![
                    Span::styled(
                        format!("── {} \u{b7} {} ", label, count),
                        Style::default().fg(p.mut_).add_modifier(Modifier::BOLD),
                    ),
                    Span::styled("─".repeat(200), Style::default().fg(p.soft)),
                ]));
            }

            if s.vault.is_some() {
                name_spans.push(Span::styled(format!(" {}", app.lock_marker), Style::default().fg(p.comment)));
            }
            name_lines.push(Line::from(name_spans));

            // Add preview lines when expanded
            let mut preview_lines: u16 = 0;
            if is_expanded {
                if let Some(preview) = app.preview_cache.get(&s.name) {
                    if let Some(ref obj) = preview.objective {
                        let truncated = truncate_str(obj, 60);
                        name_lines.push(Line::from(vec![
                            Span::styled("  goal: ", Style::default().fg(p.comment)),
                            Span::styled(truncated, Style::default().fg(p.fg)),
                        ]));
                        preview_lines += 1;
                    }
                    if let Some(ref disc) = preview.last_discovery {
                        let truncated = truncate_str(disc, 58);
                        name_lines.push(Line::from(vec![
                            Span::styled("  last: ", Style::default().fg(p.comment)),
                            Span::styled(truncated, Style::default().fg(p.yellow)),
                        ]));
                        preview_lines += 1;
                    }
                    // Show at least a "no metadata" line if everything is empty
                    if preview_lines == 0 {
                        name_lines.push(Line::from(Span::styled(
                            "  (no metadata)",
                            Style::default().fg(p.comment).add_modifier(Modifier::DIM),
                        )));
                        preview_lines += 1;
                    }
                }
            }

            let name_cell = Cell::from(ratatui::text::Text::from(name_lines));

            // Created is reference context — show the date only (the preview
            // pane carries the full timestamp). Modified is the hot column —
            // show a compact age that pairs with the recency colour.
            let created_date = s
                .created
                .as_deref()
                .map(|c| c.get(..10).unwrap_or(c).to_string())
                .unwrap_or_else(|| "-".into());
            let modified_rel = match s.modified_ts {
                Some(ts) => crate::session::relative_age(ts, now),
                None => "-".into(),
            };

            // Age rides the heat ramp and goes bold while the session is recent
            // (any heat tone other than the dormant grey), so live work pops out
            // of a list that is mostly dormant.
            let mut age_style = Style::default().fg(heat);
            if heat != p.comment {
                age_style = age_style.add_modifier(Modifier::BOLD);
            }

            // On a section-start row, every non-name column leads with the same
            // number of blank lines as the name column's spacer + divider, so
            // the real values drop into alignment with the session name below.
            let with_lead = |line: Line<'static>| -> ratatui::text::Text<'static> {
                if section_lead_count > 0 {
                    let mut lines = vec![Line::from(""); section_lead_count as usize];
                    lines.push(line);
                    ratatui::text::Text::from(lines)
                } else {
                    ratatui::text::Text::from(line)
                }
            };

            let mut cells = vec![
                name_cell,
                Cell::from(with_lead(Line::from(created_date))).style(Style::default().fg(meta_color)),
                Cell::from(with_lead(Line::from(modified_rel))).style(age_style),
            ];

            if show_secrets {
                let (secrets, secrets_color) = if s.secrets_count > 0 {
                    (s.secrets_count.to_string(), p.ink)
                } else if dimmed {
                    ("\u{b7}".to_string(), p.comment)
                } else {
                    ("\u{b7}".to_string(), p.faint)
                };
                let secrets_line = Line::from(secrets).alignment(Alignment::Center);
                cells.push(Cell::from(with_lead(secrets_line)).style(Style::default().fg(secrets_color)));
            }

            if show_todos {
                let qcolor = if dimmed {
                    p.comment
                } else if s.queue_depth > 3 {
                    p.rust
                } else if s.queue_depth > 0 {
                    p.amber
                } else {
                    p.faint
                };
                // The digit is a count, not part of the meter — it stays MUT
                // rather than riding the bar's depth-driven accent color.
                let todo_line = if s.queue_depth > 0 {
                    let digit_color = if dimmed { p.comment } else { p.mut_ };
                    Line::from(vec![
                        Span::styled(qbar(s.queue_depth), Style::default().fg(qcolor)),
                        Span::raw(" "),
                        Span::styled(s.queue_depth.to_string(), Style::default().fg(digit_color)),
                    ])
                } else {
                    Line::from(Span::styled(qbar(0), Style::default().fg(qcolor)))
                };
                cells.push(Cell::from(with_lead(todo_line)));
            }

            if show_github {
                let github = s.git_repo.clone().unwrap_or_default();
                let github_color = if dimmed {
                    p.comment
                } else if app.table_state.selected() == Some(row_idx) {
                    p.rust
                } else {
                    p.faint
                };
                if github.is_empty() {
                    cells.push(Cell::from(with_lead(Line::from(String::new()))));
                } else {
                    // Width comes from the previous frame's solved layout —
                    // widths are stable frame-to-frame — so skip truncation
                    // when it isn't known yet (first frame, or an empty table).
                    let text = match app.column_widths.last() {
                        Some(&w) if w > 0 => crate::session::truncate_repo(&github, w as usize),
                        _ => github,
                    };
                    cells.push(Cell::from(with_lead(Line::from(Span::styled(
                        text,
                        Style::default().fg(github_color),
                    )))));
                }
            }

            let extra_height = section_lead_count + preview_lines;
            let height = 1 + extra_height;
            row_heights.push(height);
            let row = Row::new(cells).height(height);

            // Flash background takes priority; otherwise the row is unstyled —
            // B′ carries row structure through the wash selection and the
            // header rule, not zebra striping.
            if let Some(flash) = app.active_flash(&s.name) {
                let bg = match flash {
                    FlashKind::Success => p.flash_success,
                    FlashKind::Error => p.flash_error,
                };
                row.style(Style::default().bg(bg))
            } else {
                row
            }
        })
        .collect();

    let table = Table::new(rows, widths)
        .header(header)
        .column_spacing(COL_SPACING)
        .row_highlight_style(Style::default().bg(p.wash).add_modifier(Modifier::BOLD))
        .highlight_symbol(format!("{SELECT_BAR} "))
        .highlight_spacing(HighlightSpacing::Always);

    frame.render_stateful_widget(table, area, &mut app.table_state);

    // Publish the row hit-map now that ratatui has finalized the scroll offset.
    // Data rows begin at relative y = 2 (header, header rule) and stack by
    // their true heights, so clicks below a group header or an expanded row
    // still resolve to the right session. Only on-screen rows are recorded.
    app.row_hit_spans.clear();
    let buf = frame.buffer_mut();
    let bottom = area.height; // no border to reserve a bottom row for
    let session_col_right = col_rects[0].x + col_rects[0].width;
    let mut y = 2u16;
    for (idx, &h) in row_heights
        .iter()
        .enumerate()
        .skip(app.table_state.offset())
    {
        if y >= bottom {
            break;
        }
        app.row_hit_spans.push((y, h, idx));

        // The in-cell dash run (name_lines, above) only ever fills the Session
        // column — the Table clips each cell's Text to that column's width.
        // Paint the rest of a divider row's width, from the Session column's
        // right edge to the table's right edge, directly into the buffer so
        // the rule reaches across the meta columns too. A section-start row
        // carries its divider as the first line of the row, one line lower
        // when it also has the blank spacer above it (every section but the
        // first — see section_lead_count above). The Table clips a partially
        // visible row's lines at the table's bottom edge; this paint must
        // clip the same way, or a divider whose row tops the last visible
        // line would land one row past the table (in the footer).
        if app.section_labels.get(idx).copied().flatten().is_some() {
            let divider_offset = if idx == 0 { 0 } else { 1 };
            if y + divider_offset < bottom {
                let divider_y = inner.y + y + divider_offset;
                for x in session_col_right..inner.x.saturating_add(inner.width) {
                    if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(x, divider_y)) {
                        cell.set_char('\u{2500}');
                        cell.set_fg(p.soft);
                    }
                }
            }
        }

        y = y.saturating_add(h);
    }

    // A single hairline rule beneath the header, drawn into the header's blank
    // bottom-margin row. Structure stays quiet — no vertical dividers or table
    // border; alignment and the wash selection carry the columns.
    let rule_y = inner.y + 1;
    for x in inner.x..inner.x.saturating_add(inner.width) {
        if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(x, rule_y)) {
            cell.set_char('\u{2500}');
            cell.set_fg(p.soft);
        }
    }

    // Recolor the selection accent bar along the rail gradient, sampled by a
    // sawtooth phase (rises linearly across PERIOD_MS, then resets to 0). We
    // locate the bar by its glyph in the selection column rather than
    // recomputing the selected row's y (rows have variable height), which
    // keeps this robust.
    let phase = {
        const PERIOD_MS: u128 = 1400;
        // Shares the frame's single wall-clock read with heat and blink.
        (now_ms % PERIOD_MS) as f32 / PERIOD_MS as f32
    };
    for y in (inner.y + 2)..inner.y.saturating_add(inner.height) {
        if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(inner.x, y)) {
            if cell.symbol() == SELECT_BAR {
                let stops: Vec<(u8, u8, u8)> = p.rail.iter().map(|c| theme::rgb_of(*c)).collect();
                let idx = (phase * (stops.len() as f32 - 1.0)).round() as u16;
                let (r, g, b) = theme::ramp(&stops, stops.len() as u16, idx.min(stops.len() as u16 - 1));
                cell.set_fg(ratatui::style::Color::Rgb(r, g, b));
                break;
            }
        }
    }
}

fn render_footer(app: &App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    // Status message takes priority in Normal and Merge mode. The merge
    // screen's `r` re-probe (load_merge_features) can set this while already
    // in Mode::Merge, unlike the `m` entry point which still runs in
    // Mode::Normal — both must paint it, or a failed re-probe silently
    // empties the list.
    if app.mode == Mode::Normal || app.mode == Mode::Merge {
        if let Some(msg) = &app.status_message {
            let color = match msg.level {
                StatusLevel::Success => p.green,
                StatusLevel::Error => p.red,
                StatusLevel::Info => p.yellow,
            };
            let footer = Paragraph::new(Line::from(vec![Span::styled(
                &msg.text,
                Style::default().fg(color),
            )]));
            frame.render_widget(footer, area);
            return;
        }
    }

    let keys = if app.mode == Mode::Normal && app.focus == Focus::Notes {
        if app.notes_focus == NotesFocus::Editing {
            "editing   Enter:save   Esc:cancel"
        } else if app.notes_focus == NotesFocus::List {
            "\u{2191}\u{2193}:select   d:delete   e:edit   Esc:back"
        } else {
            "type a task   \u{2193}:list   Enter:add   Esc:back"
        }
    } else {
        match app.mode {
            Mode::Normal if !app.marked_sessions.is_empty() => {
                "Space:mark  D:delete marked  Esc:clear marks  q:quit  Enter:open  /:search"
            }
            Mode::Normal => {
                // The hint clips at narrow widths, so the order is priority
                // order: the two archive keys sit with the session actions
                // they belong to rather than at the end where they would be
                // the first thing lost.
                "q:quit  Enter:open  n:new  d:delete  r:rename  a:archive  A:archived  Tab:queue  Space:mark  /:search  1-6:sort  ?:legend"
            }
            Mode::SessionMenu => "j/k:navigate  Enter:select  key:run directly  q/Esc:close",
            Mode::ConfirmDelete(_) => "y:confirm  n:cancel",
            Mode::ConfirmForceOpen => "y:force open  n:cancel",
            Mode::ConfirmRotate => "y:rotate  n/Esc:cancel",
            Mode::Rename | Mode::CreateSession => "Enter:confirm  Esc:cancel",
            Mode::Secrets { .. } => "j/k:navigate  v/Enter:view  d:remove  Esc:close",
            Mode::CommandOutput { .. } => "Press any key to dismiss",
            Mode::Changelog => "Esc:close",
            Mode::Legend => "Esc:close",
            Mode::Merge => "Enter:finish  j/k:select  r:refresh  Esc:back",
            Mode::Search => unreachable!(),
        }
    };
    let mut footer_spans = Vec::new();
    if !app.marked_sessions.is_empty() && matches!(app.mode, Mode::Normal) {
        footer_spans.push(Span::styled(
            format!("{} marked  ", app.marked_sessions.len()),
            Style::default().fg(p.gold).add_modifier(Modifier::BOLD),
        ));
    }
    // Parts are trimmed before rejoining: the Notes-focus hint strings above
    // use 3-space separators, which split("  ") leaves a stray leading space
    // on (e.g. "editing" then " Enter:save") — trimming normalizes every
    // part so the loop below can rejoin them with one standard 3-space gap.
    for (i, part) in keys.split("  ").map(str::trim).filter(|s| !s.is_empty()).enumerate() {
        if i > 0 {
            footer_spans.push(Span::raw("   "));
        }
        match part.split_once(':') {
            Some((k, label)) => {
                footer_spans.push(Span::styled(
                    k.to_string(),
                    Style::default().fg(p.rust).add_modifier(Modifier::BOLD),
                ));
                footer_spans.push(Span::styled(
                    format!(" {label}"),
                    Style::default().fg(p.mut_),
                ));
            }
            None => footer_spans.push(Span::styled(part.to_string(), Style::default().fg(p.mut_))),
        }
    }

    // The version corner doubles as the update badge: amber and actionable
    // when cs's caches say a newer version exists, faint otherwise.
    let version = std::env::var("CS_VERSION").unwrap_or_default();
    let (vtext, vstyle) = match &app.update_notice {
        Some(notice) => (
            format!("\u{2191} v{} available \u{b7} C:changelog", notice.version),
            Style::default().fg(p.amber).add_modifier(Modifier::BOLD),
        ),
        None if version.is_empty() => (String::new(), Style::default().fg(p.faint)),
        None => (format!("v{version}"), Style::default().fg(p.faint)),
    };
    let vw = vtext.chars().count() as u16;
    let show_version = !vtext.is_empty() && area.width > vw + 2;

    // When the version will be painted, clip the hints to leave its column
    // range (plus a 3-col gap) untouched, so the version can never land on
    // top of hint text — it used to be painted over whatever the hints
    // Paragraph had already drawn there.
    let hints_area = if show_version {
        Rect { width: area.width.saturating_sub(vw + 3), ..area }
    } else {
        area
    };
    let footer = Paragraph::new(Line::from(footer_spans));
    frame.render_widget(footer, hints_area);

    if show_version {
        let vrect = Rect { x: area.x + area.width - vw, width: vw, ..area };
        frame.render_widget(Paragraph::new(Span::styled(vtext, vstyle)), vrect);
    }
}

fn render_search_bar(app: &App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    let mut spans = vec![
        Span::styled("/ ", Style::default().fg(p.gold)),
        Span::styled(app.search_input.before_cursor(), Style::default().fg(p.fg)),
        Span::styled("\u{2588}", Style::default().fg(p.fg)),
        Span::styled(app.search_input.after_cursor(), Style::default().fg(p.fg)),
    ];
    // Only hinted while the input is empty, so it never crowds a real query.
    if app.search_input.text().is_empty() {
        spans.push(Span::styled(
            "  #tag filters",
            Style::default().fg(p.faint).add_modifier(Modifier::DIM),
        ));
    }
    let paragraph = Paragraph::new(Line::from(spans));
    frame.render_widget(paragraph, area);
}

/// The session menu: a floating list of the actions the selected row accepts.
/// Rows come from `App::menu_rows`, so MENU_ITEMS stays the single place an
/// entry is declared — the renderer used to keep a second copy of the labels.
fn render_session_menu(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let title = app
        .selected_session()
        .map(|s| s.name.clone())
        .unwrap_or_else(|| "session".to_string());
    let rows = app.menu_rows();
    // Keys are right-padded to the widest one ("Enter") so the labels line up
    // in a column instead of stepping in and out with each key's width.
    let key_w = rows.iter().map(|(k, _, _)| k.width()).max().unwrap_or(1);

    let lines: Vec<Line> = rows
        .iter()
        .enumerate()
        .map(|(i, (key, label, available))| {
            let selected = i == app.menu_selected;
            let (key_color, label_color) = if !*available {
                (p.comment, p.comment)
            } else if selected {
                (p.gold, p.fg)
            } else {
                (p.gold, p.comment)
            };
            let label_style = if selected {
                Style::default().fg(label_color).add_modifier(Modifier::BOLD)
            } else {
                Style::default().fg(label_color)
            };
            Line::from(vec![
                Span::styled(
                    if selected { " >> " } else { "    " },
                    Style::default().fg(p.gold).add_modifier(Modifier::BOLD),
                ),
                Span::styled(
                    format!("[{}]{:pad$} ", key, "", pad = key_w - key.width()),
                    Style::default().fg(key_color).add_modifier(Modifier::BOLD),
                ),
                Span::styled(*label, label_style),
            ])
        })
        .collect();

    let height = (lines.len() as u16 + 2).min(frame.area().height);
    // Sized to the longest entry, not to a share of the screen: a six-line
    // menu at a fixed percentage reads as a mostly-empty box on a wide
    // terminal. Two borders plus a trailing column of padding, and never
    // narrower than the title it frames.
    let content_w = lines.iter().map(|l| l.width() as u16).max().unwrap_or(20);
    let width = (content_w + 3).max(title.width() as u16 + 4);
    let popup_area = centered_cols(width, height, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.strong))
        .title(format!(" {} ", title))
        .title_style(Style::default().fg(p.ink).add_modifier(Modifier::BOLD));
    frame.render_widget(Paragraph::new(lines).block(block), popup_area);
}

fn render_confirm_delete(app: &App, confirm: &DeleteConfirm, name: &str, frame: &mut Frame) {
    let p = app.theme;
    let remaining = app.delete_countdown_remaining();

    let adopted = app.sessions.iter().any(|s| s.name == name && s.is_adopted);
    let (question, note) = if adopted {
        (format!("Remove adopted session '{}'?", name), "(removes symlink only, project preserved)")
    } else {
        (format!("Delete session '{}'?", name), "This cannot be undone.")
    };

    let hint = if remaining > 0 {
        format!("[y] Confirm ({}...)  [n/Esc] Cancel", remaining)
    } else {
        "[y] Confirm  [n/Esc] Cancel".to_string()
    };
    let hint_color = if remaining > 0 { p.comment } else { p.fg };

    // Borders, question, note, the blank above the hint and the hint.
    let fixed_rows = 6;
    let columns = popup_columns(50, frame.area());
    let separator = grant_separator(confirm, frame.area().height, fixed_rows);
    let grants = grant_rows(confirm, separator);
    let warnings = warning_lines(&confirm.warnings, frame.area().height, fixed_rows + grants, columns, p.red);
    let popup_area = centered_rect(50, fixed_rows + warnings.len() as u16 + grants, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.red))
        .title(" Confirm Delete ")
        .title_style(Style::default().fg(p.red).add_modifier(Modifier::BOLD));

    let mut lines = vec![one_row(&question, columns, p.fg), one_row(note, columns, p.fg)];
    lines.extend(warnings);
    push_grant_lines(&mut lines, confirm, columns, p.fg, separator);
    lines.push(Line::from(""));
    lines.push(one_row(&hint, columns, hint_color));
    let text = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(text, popup_area);
}

fn render_confirm_batch_delete(app: &App, confirm: &DeleteConfirm, names: &[String], frame: &mut Frame) {
    let p = app.theme;
    let count = names.len();
    let remaining = app.delete_countdown_remaining();

    let list = if names.len() <= 5 {
        names.join(", ")
    } else {
        format!("{}, ... and {} more", names[..4].join(", "), names.len() - 4)
    };

    let hint = if remaining > 0 {
        format!("[y] Confirm ({}...)  [n/Esc] Cancel", remaining)
    } else {
        "[y] Confirm  [n/Esc] Cancel".to_string()
    };
    let hint_color = if remaining > 0 { p.comment } else { p.fg };

    // Borders, question, names, the blank above the note, the note and the hint.
    let fixed_rows = 7;
    let columns = popup_columns(55, frame.area());
    let separator = grant_separator(confirm, frame.area().height, fixed_rows);
    let grants = grant_rows(confirm, separator);
    let warnings = warning_lines(&confirm.warnings, frame.area().height, fixed_rows + grants, columns, p.red);
    let popup_area = centered_rect(55, fixed_rows + warnings.len() as u16 + grants, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.red))
        .title(format!(" Delete {} sessions ", count))
        .title_style(Style::default().fg(p.red).add_modifier(Modifier::BOLD));

    let mut lines = vec![one_row(&format!("Delete {} sessions?", count), columns, p.fg), one_row(&list, columns, p.comment)];
    lines.extend(warnings);
    push_grant_lines(&mut lines, confirm, columns, p.fg, separator);
    lines.push(Line::from(""));
    lines.push(one_row("This cannot be undone.", columns, p.red));
    lines.push(one_row(&hint, columns, hint_color));
    let text = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(text, popup_area);
}

/// The escalations a delete confirm offers, each with its key and whether
/// it is granted: the confirm refuses what is not granted, as `cs -rm` does
/// without --delete-files or --force.
fn grant_lines(confirm: &DeleteConfirm) -> Vec<String> {
    let state = |on: bool| if on { "yes" } else { "no" };
    let mut lines = Vec::new();
    if confirm.offers.unowned_files {
        lines.push(format!("[D] Delete those files too: {}", state(confirm.grants.unowned_files)));
    }
    if confirm.offers.past_live_lock {
        lines.push(format!("[F] Remove although live: {}", state(confirm.grants.past_live_lock)));
    }
    lines
}

/// Whether the grant lines get a blank separator above them: they do,
/// unless warnings exist and the `height`-row screen would leave them no row
/// with it but one without it. That row then holds the warning or their
/// count, directly over the grant it explains. `fixed_rows` are the popup's
/// rows besides its warnings and grants.
fn grant_separator(confirm: &DeleteConfirm, height: u16, fixed_rows: u16) -> bool {
    confirm.warnings.is_empty() || height != fixed_rows + grant_rows(confirm, true)
}

/// Rows the grant lines take: the blank separator when `separator`, then
/// one row each.
fn grant_rows(confirm: &DeleteConfirm, separator: bool) -> u16 {
    let n = grant_lines(confirm).len() as u16;
    if n == 0 { 0 } else { separator as u16 + n }
}

fn push_grant_lines(lines: &mut Vec<Line<'static>>, confirm: &DeleteConfirm, columns: u16, color: Color, separator: bool) {
    let grants = grant_lines(confirm);
    if grants.is_empty() {
        return;
    }
    if separator {
        lines.push(Line::from(""));
    }
    for text in grants {
        lines.push(one_row(&text, columns, color));
    }
}

/// A delete popup line that takes one row of the popup's `columns`: text
/// wider than that is shortened in the middle, as listing entries are, so
/// the rows the popup counts are the rows it draws.
fn one_row(text: &str, columns: u16, color: Color) -> Line<'static> {
    Line::from(Span::styled(untracked::shortened(text, columns as usize), Style::default().fg(color)))
}

/// The delete warnings as confirm popup lines: a blank separator, then each
/// warning, a listing of files git does not track one entry per row (as
/// `cs -rm` prints it) under its own. The lines take at most the rows a
/// `height`-row screen leaves a popup whose other lines take `other`, so its
/// grant and key hint stay on screen: each warning gets its row first, and
/// the entries share what is left, the first warnings' first, fewer than the
/// usual twenty when they would not fit and none once the rows run out. When
/// even one row per warning does not fit, the last row counts the warnings
/// left out. When the screen leaves a single row, it holds that warning or
/// the count, with no blank separator above it. A warning and an entry are
/// each one row of the popup's `columns`: one too wide for it is shortened
/// in the middle.
fn warning_lines(warnings: &[DeleteWarning], height: u16, other: u16, columns: u16, color: Color) -> Vec<Line<'static>> {
    let room = (height as usize).saturating_sub(other as usize);
    if warnings.is_empty() || room == 0 {
        return Vec::new();
    }
    let style = Style::default().fg(color);
    let (mut lines, rows) = if room == 1 { (Vec::new(), 1) } else { (vec![Line::from("")], room - 1) };
    if warnings.len() > rows {
        let shown = rows - 1;
        lines.extend(warnings[..shown].iter().map(|w| one_row(&w.text, columns, color)));
        lines.push(one_row(&format!("... and {} more warnings", warnings.len() - shown), columns, color));
        return lines;
    }
    let mut rows_left = rows - warnings.len();
    for warning in warnings {
        lines.push(one_row(&warning.text, columns, color));
        let entries = &warning.entries;
        if rows_left == 0 {
            continue;
        }
        let shown = if entries.len() <= rows_left.min(untracked::SHOWN_ENTRIES) {
            entries.len()
        } else {
            rows_left.min(untracked::SHOWN_ENTRIES + 1) - 1
        };
        for text in untracked::entry_lines_within(entries, shown, columns as usize) {
            rows_left -= 1;
            lines.push(Line::from(Span::styled(text, style)));
        }
    }
    lines
}

fn render_confirm_force_open(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let session = match app.selected_session() {
        Some(s) => s,
        None => return,
    };

    let pid_text = match session.liveness {
        crate::session::Liveness::Shared { claude, codex, .. } => format!("\n(Claude pid {claude}, Codex pid {codex})"),
        state => state.lock_pid().map(|pid| format!(" (PID {pid})")).unwrap_or_default(),
    };

    let msg = format!(
        "Session '{}' is live{}.\nForce open?",
        session.name, pid_text
    );

    let popup_area = centered_rect(50, 6, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.yellow))
        .title(" Locked Session ")
        .title_style(Style::default().fg(p.yellow).add_modifier(Modifier::BOLD));
    let text = Paragraph::new(msg)
        .style(Style::default().fg(p.fg))
        .block(block)
        .wrap(Wrap { trim: true });
    frame.render_widget(text, popup_area);
}

fn render_confirm_rotate(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let session = match app.selected_session() {
        Some(s) => s,
        None => return,
    };
    // "your narrative in X", not "X's narrative": rotation resolves the CALLER's
    // actor slug, so on a session whose narrative belongs to someone else the
    // promise would be one cs cannot keep (it exits with "No narrative for
    // actor <you>").
    let msg = format!(
        "Rotate your narrative in {}?\nArchives its oldest sections and commits.\nNothing happens if it is under budget.",
        session.name
    );
    let popup_area = centered_rect(50, 7, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.yellow))
        .title(" Rotate narrative ")
        .title_style(Style::default().fg(p.yellow).add_modifier(Modifier::BOLD));
    let text = Paragraph::new(msg)
        .style(Style::default().fg(p.fg))
        .block(block)
        .wrap(Wrap { trim: true });
    frame.render_widget(text, popup_area);
}

fn render_rename_dialog(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let popup_area = centered_rect(50, 5, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.gold))
        .title(" Rename Session ")
        .title_style(Style::default().fg(p.gold).add_modifier(Modifier::BOLD));

    let line = Line::from(vec![
        Span::styled(app.rename_input.before_cursor(), Style::default().fg(p.fg)),
        Span::styled("\u{2588}", Style::default().fg(p.fg)),
        Span::styled(app.rename_input.after_cursor(), Style::default().fg(p.fg)),
    ]);
    let text = Paragraph::new(line)
        .style(Style::default().fg(p.fg))
        .block(block);
    frame.render_widget(text, popup_area);
}

fn render_create_dialog(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let popup_area = centered_rect(50, 5, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.green))
        .title(" New Session ")
        .title_style(Style::default().fg(p.green).add_modifier(Modifier::BOLD));

    let line = Line::from(vec![
        Span::styled(app.create_input.before_cursor(), Style::default().fg(p.fg)),
        Span::styled("\u{2588}", Style::default().fg(p.fg)),
        Span::styled(app.create_input.after_cursor(), Style::default().fg(p.fg)),
    ]);
    let text = Paragraph::new(line)
        .style(Style::default().fg(p.fg))
        .block(block);
    frame.render_widget(text, popup_area);
}

fn render_secrets_popup(app: &App, list: &SecretsList, revealed: Option<&Reveal>, frame: &mut Frame) {
    let p = app.theme;
    let session_name = app
        .selected_session()
        .map(|s| s.name.as_str())
        .unwrap_or("?");

    let height = (list.names.len() as u16 + 3).max(5).min(20);
    let popup_area = centered_rect(50, height, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.orange))
        .title(format!(" Secrets - {} ", session_name))
        .title_style(Style::default().fg(p.orange).add_modifier(Modifier::BOLD));

    if list.names.is_empty() {
        let paragraph = Paragraph::new("No secrets stored")
            .style(Style::default().fg(p.comment))
            .block(block);
        frame.render_widget(paragraph, popup_area);
        return;
    }

    let lines: Vec<Line> = list
        .names
        .iter()
        .enumerate()
        .map(|(i, name)| {
            let is_selected = i == list.selected;
            let shown = revealed.filter(|r| &r.key == name);

            let mut spans = Vec::new();
            if is_selected {
                spans.push(Span::styled(
                    ">> ",
                    Style::default().fg(p.gold).add_modifier(Modifier::BOLD),
                ));
                spans.push(Span::styled(
                    name.as_str(),
                    Style::default().fg(p.fg).add_modifier(Modifier::BOLD),
                ));
            } else {
                spans.push(Span::styled("   ", Style::default()));
                spans.push(Span::styled(name.as_str(), Style::default().fg(p.comment)));
            }

            if let Some(Reveal { value, .. }) = shown {
                let remaining = app.peek_remaining();
                let display_val = truncate_str(value, 30);
                spans.push(Span::styled("  ", Style::default()));
                spans.push(Span::styled(
                    display_val,
                    Style::default().fg(p.yellow),
                ));
                spans.push(Span::styled(
                    format!(" ({}s)", remaining),
                    Style::default().fg(p.comment),
                ));
            }

            Line::from(spans)
        })
        .collect();

    let paragraph = Paragraph::new(lines).block(block);
    frame.render_widget(paragraph, popup_area);
}

fn render_command_output(text: &str, p: Palette, frame: &mut Frame) {
    let popup_area = centered_rect(80, 20, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.orange))
        .title(" Output ")
        .title_style(Style::default().fg(p.orange).add_modifier(Modifier::BOLD));
    let paragraph = Paragraph::new(text.to_string())
        .style(Style::default().fg(p.fg))
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, popup_area);
}

/// Centered overlay listing the pending update's release-note summaries from
/// cs's notes cache; a tombstoned or missing cache gets a pointer to the CLI.
fn render_changelog(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let notice = match &app.update_notice {
        Some(n) => n,
        None => return,
    };

    let mut lines: Vec<Line> = vec![Line::default()];
    if notice.notes.is_empty() {
        lines.push(Line::from(Span::styled(
            "  release notes unavailable \u{2014} run cs -update --check",
            Style::default().fg(p.faint),
        )));
    } else {
        for (ver, summary) in &notice.notes {
            if ver == "+" {
                lines.push(Line::from(Span::styled(
                    format!("       {summary}"),
                    Style::default().fg(p.faint).add_modifier(Modifier::DIM),
                )));
            } else {
                lines.push(Line::from(vec![
                    Span::styled(
                        format!("  {ver:>9}  "),
                        Style::default().fg(p.gold).add_modifier(Modifier::BOLD),
                    ),
                    Span::styled(summary.clone(), Style::default().fg(p.ink)),
                ]));
            }
        }
    }
    lines.push(Line::default());
    lines.push(Line::from(Span::styled(
        "  update with: cs -update",
        Style::default().fg(p.faint).add_modifier(Modifier::DIM),
    )));

    let height = (lines.len() as u16 + 2).min(frame.area().height.saturating_sub(2));
    let popup_area = centered_rect(70, height, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.amber))
        .title(format!(" update available \u{2014} v{} ", notice.version))
        .title_style(Style::default().fg(p.amber).add_modifier(Modifier::BOLD));
    let paragraph = Paragraph::new(lines)
        .block(block)
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, popup_area);
}

/// Centered overlay explaining the gutter glyphs and row colors of the
/// session table. Swatches use the same palette colors the rows use, so the
/// legend stays true in both themes.
fn render_legend(app: &App, frame: &mut Frame) {
    let p = app.theme;
    let entry = |glyph: &str, color: Color, bold: bool, label: &str| -> Line<'static> {
        let mut style = Style::default().fg(color);
        if bold {
            style = style.add_modifier(Modifier::BOLD);
        }
        Line::from(vec![
            Span::styled(format!("  {glyph:^3} "), style),
            Span::styled(label.to_string(), Style::default().fg(p.ink)),
        ])
    };
    let lines: Vec<Line> = vec![
        Line::default(),
        entry("\u{25cf}", p.green, false, "recency dot \u{2014} green when recently active, fading to grey as the session goes dormant"),
        entry("\u{25a0}", p.teal, false, "live \u{2014} conversation open right now, pid or heartbeat (in place of the recency dot)"),
        entry("*", p.gold, true, "marked with Space for batch actions (D deletes the marked set)"),
        entry("\u{25aa}", p.gold, false, "has stored secrets (shown here when the SECRETS column is hidden)"),
        entry("\u{2709}", p.amber, false, "unread cross-session mail (cs -msg) \u{2014} the number is the count not yet read"),
        entry("\u{2500}", p.comment, false, "dim grey row \u{2014} archived session, or not matching the current search"),
        entry("\u{25b6}", p.teal, false, "queue pane: the queue task Claude is actively working right now"),
        Line::default(),
    ];

    let height = (lines.len() as u16 + 2).min(frame.area().height.saturating_sub(2));
    let popup_area = centered_rect(80, height, frame.area());
    frame.render_widget(Clear, popup_area);
    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(p.strong))
        .title(" legend ")
        .title_style(Style::default().fg(p.ink).add_modifier(Modifier::BOLD));
    let paragraph = Paragraph::new(lines).block(block).wrap(Wrap { trim: false });
    frame.render_widget(paragraph, popup_area);
}

/// A body-section header for the preview pane: a muted accent bar, then the
/// label in bold. Shared by every section so the accent stays uniform.
fn section_header(label: impl Into<String>, p: Palette) -> Line<'static> {
    Line::from(vec![
        Span::styled("\u{258f} ", Style::default().fg(p.ember)),
        Span::styled(
            label.into(),
            Style::default().fg(p.mut_).add_modifier(Modifier::BOLD),
        ),
    ])
}

/// Rounded card with a HERO-ramp top border and the title set into the frame.
/// Paints over the edge cells of `area`; callers render content in the inset
/// interior first.
fn card_frame(buf: &mut Buffer, area: Rect, title: &str, side: Color, p: Palette) {
    if area.width < 4 || area.height < 2 {
        return;
    }
    let stops: Vec<(u8, u8, u8)> = p.hero.iter().map(|c| theme::rgb_of(*c)).collect();
    let mut top: Vec<char> = vec!['\u{256d}'];
    top.extend(format!(" {} ", title).chars());
    while (top.len() as u16) < area.width - 1 {
        top.push('\u{2500}');
    }
    top.truncate(area.width as usize - 1);
    top.push('\u{256e}');
    for (i, ch) in top.iter().enumerate() {
        let (r, g, b) = theme::ramp(&stops, area.width, i as u16);
        if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(area.x + i as u16, area.y))
        {
            cell.set_char(*ch).set_fg(Color::Rgb(r, g, b));
        }
    }
    for y in (area.y + 1)..(area.y + area.height - 1) {
        for x in [area.x, area.x + area.width - 1] {
            if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(x, y)) {
                cell.set_char('\u{2502}').set_fg(side);
            }
        }
    }
    let by = area.y + area.height - 1;
    for x in area.x..area.x + area.width {
        let ch = if x == area.x {
            '\u{2570}'
        } else if x == area.x + area.width - 1 {
            '\u{256f}'
        } else {
            '\u{2500}'
        };
        if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(x, by)) {
            cell.set_char(ch).set_fg(side);
        }
    }
}

/// The preview's repo row: the session's own remote when it has one, else
/// the checkout an adopted subfolder session lives in, else a dash.
fn repo_value(app: &App, session: &crate::session::Session) -> String {
    if let Some(repo) = &session.git_repo {
        return repo.clone();
    }
    match app.preview_cache.get(&session.name).and_then(|preview| preview.subfolder_of.as_ref()) {
        Some(top) => format!("subfolder of {}", top.display()),
        None => "\u{2014}".into(),
    }
}

/// The preview's Checkouts section for session `name`: a line per row
/// `cs -checkouts` printed that names it as member or group (kind,
/// group/job, id), the row's next action wrapped and indented beneath it, a
/// failed read's reason, and a count of lines that were no row. Empty, and so
/// hidden, when there is none of these.
fn checkouts_section(app: &App, name: &str, width: usize) -> Vec<Line<'static>> {
    let p = app.theme;
    let mut body: Vec<Line<'static>> = Vec::new();
    match &app.checkouts {
        crate::app::CheckoutView::Unread => {}
        crate::app::CheckoutView::Failed(why) => body.push(Line::from(vec![
            Span::raw("  "),
            Span::styled(format!("cs -checkouts failed: {why}"), Style::default().fg(p.red)),
        ])),
        crate::app::CheckoutView::Read(rows) => {
            for row in crate::checkouts::naming(rows, name) {
                let owner = match (&row.group, &row.job) {
                    (Some(group), Some(job)) => Some(format!("{group}/{job}")),
                    (Some(group), None) => Some(group.clone()),
                    _ => None,
                };
                let head: Vec<String> = [Some(row.kind.word().to_string()), owner, row.id.clone()].into_iter().flatten().collect();
                body.push(Line::from(vec![
                    Span::raw("  "),
                    Span::styled(truncate_str(&head.join("  "), width.saturating_sub(2)), Style::default().fg(p.ink)),
                ]));
                if let Some(next) = &row.next {
                    for (start, end) in wrap_cols_ranges(next, width.saturating_sub(4)) {
                        body.push(Line::from(vec![
                            Span::raw("    "),
                            Span::styled(next[start..end].to_string(), Style::default().fg(p.mut_)),
                        ]));
                    }
                }
            }
            if rows.malformed > 0 {
                let what = if rows.malformed == 1 { "line" } else { "lines" };
                body.push(Line::from(vec![
                    Span::raw("  "),
                    Span::styled(
                        format!("{} {what} from cs -checkouts could not be read", rows.malformed),
                        Style::default().fg(p.red),
                    ),
                ]));
            }
        }
    }
    if body.is_empty() {
        return body;
    }
    let mut lines = vec![section_header("Checkouts", p)];
    lines.extend(body);
    lines.push(Line::from(""));
    lines
}

fn render_preview_pane(app: &App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    // Two clear columns inside each border so the content never touches the
    // frame; the blank lead line below gives the title row headroom.
    let inner = area.inner(Margin::new(3, 1));

    let session = match app.selected_session() {
        Some(s) => s,
        None => {
            let paragraph =
                Paragraph::new("No session selected").style(Style::default().fg(p.faint));
            frame.render_widget(paragraph, inner);
            card_frame(frame.buffer_mut(), area, "preview", p.strong, p);
            return;
        }
    };

    let mut lines: Vec<Line> = Vec::new();
    lines.push(Line::default());
    lines.push(Line::from(Span::styled(
        session.name.as_str(),
        Style::default().fg(p.ink).add_modifier(Modifier::BOLD),
    )));

    // Labeled meta rows: label FAINT at the pane's left edge, value at a fixed
    // column so the block reads as a table even without rules between rows.
    // (value, colour, optional leading dot in its own colour)
    // What Claude Code says the session is doing, appended to the live states
    // only: on a dormant session any surviving record is stale by definition.
    let agent = session
        .agent_status
        .as_deref()
        .map(|s| format!(" \u{b7} {s}"))
        .unwrap_or_default();
    let (state_value, state_color, state_dot) = if let crate::session::Liveness::Shared { claude, server, .. } = session.liveness {
        let holder = match server {
            Some(pid) => format!("Claude remote {pid}"),
            None => format!("Claude pid {claude}"),
        };
        (format!("■ live · {holder}{agent}"), p.teal, None)
    } else if let crate::session::Liveness::Served { server, .. } = session.liveness {
        // Served by `cs <name> --remote`: the pid worth showing is the server's.
        (
            format!("\u{25a0} live \u{b7} remote {}{}", server, agent),
            p.teal,
            None,
        )
    } else if let crate::session::Liveness::Codex(pid) = session.liveness {
        (format!("■ live · Codex pid {pid}"), p.teal, None)
    } else if let Some(pid) = session.liveness.lock_pid() {
        (
            format!("\u{25a0} live \u{b7} pid {}{}", pid, agent),
            p.teal,
            None,
        )
    } else if session.liveness.is_live() {
        // Breathing without a lock: opened outside cs, no PID to show.
        (format!("\u{25a0} live \u{b7} heartbeat{}", agent), p.teal, None)
    } else if session.archived {
        ("archived".to_string(), p.faint, None)
    } else {
        // Dormant: the dot mirrors the row's heat colour; the word keeps
        // the state grey, never teal.
        (
            "dormant".to_string(),
            p.comment,
            Some(p.heat_color(session.modified_ts)),
        )
    };
    let mut meta: Vec<(&str, String, Color, Option<Color>)> = vec![
        ("created", session.created.clone().unwrap_or_else(|| "\u{2014}".into()), p.ink, None),
        ("modified", session.modified.clone().unwrap_or_else(|| "\u{2014}".into()), p.ink, None),
        ("state", state_value, state_color, state_dot),
    ];
    if let crate::session::Liveness::Shared { codex, .. } = session.liveness {
        meta.push(("", format!("         Codex pid {codex}"), p.teal, None));
    }
    meta.push(("repo", repo_value(app, session), p.ink, None));
    // Worktree lineage: a task session names its base; a base session lists
    // its feature worktrees.
    if let Some((base, task)) = crate::session::worktree_parts(&session.name) {
        meta.push(("worktree", format!("@{task} \u{b7} off {base}"), p.ink, None));
    } else {
        let features: Vec<String> = app
            .sessions
            .iter()
            .filter_map(|s| {
                crate::session::worktree_parts(&s.name)
                    .and_then(|(b, t)| (b == session.name).then(|| format!("@{t}")))
            })
            .collect();
        if !features.is_empty() {
            meta.push(("features", features.join(", "), p.ink, None));
        }
    }
    if !session.tags.is_empty() {
        meta.push(("tags", session.tags.join(", "), p.mut_, None));
    }
    match session.vault {
        Some(crate::session::Vault::Locked) => meta.push(("vault", "locked".into(), p.red, None)),
        Some(crate::session::Vault::Unlocked) => meta.push(("vault", "unlocked".into(), p.ink, None)),
        None => {}
    }
    let cached_preview = app.preview_cache.get(&session.name);
    if let Some(preview) = cached_preview {
        meta.push((
            "objective",
            preview.objective.clone().unwrap_or_else(|| "\u{2014}".into()),
            p.ink,
            None,
        ));
        meta.push((
            "narrative",
            preview.last_discovery.clone().unwrap_or_else(|| "\u{2014}".into()),
            p.mut_,
            None,
        ));
    }
    const VALUE_COL: usize = 11;
    let value_width = (inner.width as usize).saturating_sub(VALUE_COL);
    for (label, value, color, dot) in &meta {
        let pad = VALUE_COL.saturating_sub(label.len());
        let mut spans = vec![
            Span::styled(*label, Style::default().fg(p.faint)),
            Span::raw(" ".repeat(pad)),
        ];
        // A dot colour renders as its own leading span; the state row uses
        // it to mirror the list row's heat marker.
        let mut width = value_width;
        if let Some(dot_color) = dot {
            spans.push(Span::styled("\u{25cf} ", Style::default().fg(*dot_color)));
            width = width.saturating_sub(2);
        }
        spans.push(Span::styled(truncate_str(value, width), Style::default().fg(*color)));
        lines.push(Line::from(spans));
    }
    lines.push(Line::from(""));
    lines.extend(checkouts_section(app, &session.name, inner.width as usize));

    // Body sections from .cs/ files, once the worker has read them.
    match cached_preview {
        Some(preview) => {
            if !preview.discoveries.is_empty() {
                lines.push(section_header("Discoveries", p));
                for disc in &preview.discoveries {
                    let truncated = truncate_str(disc, (inner.width as usize).saturating_sub(4));
                    lines.push(Line::from(vec![
                        Span::styled("  - ", Style::default().fg(p.faint)),
                        Span::styled(truncated, Style::default().fg(p.mut_)),
                    ]));
                }
                lines.push(Line::from(""));
            }

            if !preview.memory_entries.is_empty() {
                lines.push(section_header("Memory", p));
                for entry in &preview.memory_entries {
                    let truncated = truncate_str(entry, (inner.width as usize).saturating_sub(4));
                    lines.push(Line::from(vec![
                        Span::raw("  "),
                        Span::styled(truncated, Style::default().fg(p.faint)),
                    ]));
                }
                lines.push(Line::from(""));
            }

            if !preview.contributors.is_empty() {
                lines.push(section_header("Contributors", p));
                for c in &preview.contributors {
                    let truncated = truncate_str(c, (inner.width as usize).saturating_sub(4));
                    lines.push(Line::from(vec![
                        Span::raw("  "),
                        Span::styled(truncated, Style::default().fg(p.faint)),
                    ]));
                }
            }

            if preview.discoveries.is_empty()
                && preview.memory_entries.is_empty()
                && preview.contributors.is_empty()
            {
                lines.push(Line::from(Span::styled(
                    "no additional metadata",
                    Style::default().fg(p.faint).add_modifier(Modifier::DIM),
                )));
            }
        }
        None => {
            // The worker holds this session and has not answered yet.
            lines.push(Line::from(Span::styled(
                "loading\u{2026}",
                Style::default().fg(p.faint).add_modifier(Modifier::DIM),
            )));
        }
    }

    let paragraph = Paragraph::new(lines).wrap(Wrap { trim: true });
    frame.render_widget(paragraph, inner);
    card_frame(frame.buffer_mut(), area, "preview", p.strong, p);
}

fn render_notes_pane(app: &App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    let focused = app.focus == Focus::Notes;
    let input_focused = focused && app.notes_focus == NotesFocus::Input;
    let list_focused = focused && app.notes_focus == NotesFocus::List;

    // Focus brightens the card's side/bottom border from soft to strong; the
    // top border always carries the HERO ramp regardless of focus.
    let side = if focused { p.strong } else { p.soft };
    let inner = area.inner(Margin::new(1, 1));
    // Input and list rows sit one clear column inside the frame on each side
    // (their own leading-space spans add the second); the separator rule keeps
    // full bleed to the border.
    let pad_h = |r: Rect| r.inner(Margin::new(1, 0));

    // Input block on top (grows with wrapped text, capped), a full-width
    // separator rule, then the task list. The input's height must be known
    // before the layout splits, so its lines are built first.
    let input_inner = inner.width.saturating_sub(4) as usize; // rect inset + pad column each side
    let input_lines: Vec<Line> = if app.notes_focus == NotesFocus::Editing {
        vec![Line::from(Span::styled(
            format!(" editing {} \u{b7} Enter saves \u{b7} Esc cancels", app.notes_selected + 1),
            Style::default().fg(p.faint).add_modifier(Modifier::DIM),
        ))]
    } else if input_focused {
        cursor_wrap_spans(
            app.queue_input.text(),
            app.queue_input.before_cursor().len(),
            input_inner,
            MAX_INPUT_ROWS,
            Style::default().fg(p.ink),
            Style::default().fg(p.amber),
        )
        .into_iter()
        .map(|mut spans| {
            let mut cells = vec![Span::raw(" ")];
            cells.append(&mut spans);
            Line::from(cells)
        })
        .collect()
    } else if app.queue_input.text().is_empty() {
        vec![Line::from(Span::styled(
            " Tab to add a task\u{2026}",
            Style::default().fg(p.faint).add_modifier(Modifier::DIM),
        ))]
    } else {
        wrap_cols_ranges(app.queue_input.text(), input_inner)
            .into_iter()
            .take(MAX_INPUT_ROWS)
            .map(|(s, e)| {
                Line::from(vec![
                    Span::raw(" "),
                    Span::styled(
                        app.queue_input.text()[s..e].to_string(),
                        Style::default().fg(p.ink),
                    ),
                ])
            })
            .collect()
    };
    let input_height = input_lines.len().max(1) as u16;

    let rows = Layout::vertical([
        Constraint::Length(1), // headroom under the title
        Constraint::Length(input_height),
        Constraint::Length(1),
        Constraint::Min(0),
    ])
    .split(inner);

    frame.render_widget(Paragraph::new(input_lines), pad_h(rows[1]));

    // Separator between the input and the list, matching the panel border.
    let rule = "\u{2500}".repeat(rows[2].width as usize);
    frame.render_widget(
        Paragraph::new(Line::from(Span::styled(rule, Style::default().fg(side)))),
        rows[2],
    );

    // Numbered list of queued tasks, each shown in full: long tasks wrap onto
    // continuation rows indented under the text column. The highlighted row
    // shows an amber marker; the row being edited becomes an italic text field
    // whose block cursor wraps with the text.
    let tasks = app
        .selected_session()
        .map(|s| crate::session::read_queue(&s.name))
        .unwrap_or_default();
    // While the drain is live, the first queued line gets the teal working
    // marker below. The task Claude is working is the one queue.current names,
    // which is the first line unless that task was removed or a task that sorts
    // ahead of it was queued since.
    let drain_active = !tasks.is_empty()
        && app
            .selected_session()
            .map(|s| crate::session::queue_active(&s.name))
            .unwrap_or(false);

    let inner_cols = pad_h(rows[3]).width as usize;
    let list_lines: Vec<Line> = if tasks.is_empty() {
        vec![Line::from(Span::styled(
            " (no queued tasks)",
            Style::default().fg(p.faint).add_modifier(Modifier::DIM),
        ))]
    } else {
        tasks
            .iter()
            .enumerate()
            .flat_map(|(i, task)| {
                let editing = app.notes_focus == NotesFocus::Editing && i == app.notes_selected;
                let highlighted =
                    editing || (list_focused && i == app.notes_selected);
                let working = drain_active && i == 0;
                let (marker, marker_color) = if highlighted {
                    ("\u{25b8} ", p.amber)
                } else if working {
                    ("\u{25b6} ", p.teal)
                } else {
                    ("  ", p.faint)
                };
                let num_color = if working { p.teal } else { marker_color };
                let num = format!("{}. ", i + 1);
                // Columns available for the task text: left pad(1) + marker(2) +
                // number, plus a matching 1-column right margin so wrapped text
                // and the edit cursor stay off the border.
                let prefix_cols = 1 + 2 + num.chars().count();
                let avail = inner_cols.saturating_sub(prefix_cols + 1);
                let prefix = vec![
                    Span::raw(" "), // left padding
                    Span::styled(marker, Style::default().fg(marker_color)),
                    Span::styled(num, Style::default().fg(num_color)),
                ];
                let indent = " ".repeat(prefix_cols);
                let body: Vec<Vec<Span>> = if editing {
                    let italic = Style::default().fg(p.ink).add_modifier(Modifier::ITALIC);
                    cursor_wrap_spans(
                        app.queue_input.text(),
                        app.queue_input.before_cursor().len(),
                        avail,
                        MAX_INPUT_ROWS,
                        italic,
                        Style::default().fg(p.amber),
                    )
                } else {
                    let mut text_style = Style::default().fg(p.ink);
                    if highlighted {
                        text_style = text_style.add_modifier(Modifier::BOLD);
                    }
                    wrap_cols_ranges(task, avail)
                        .into_iter()
                        .map(|(s, e)| vec![Span::styled(task[s..e].to_string(), text_style)])
                        .collect()
                };
                body.into_iter()
                    .enumerate()
                    .map(|(row, mut spans)| {
                        let mut cells = if row == 0 {
                            prefix.clone()
                        } else {
                            vec![Span::raw(indent.clone())]
                        };
                        cells.append(&mut spans);
                        Line::from(cells)
                    })
                    .collect::<Vec<_>>()
            })
            .collect()
    };
    let list = Paragraph::new(list_lines);
    frame.render_widget(list, pad_h(rows[3]));

    card_frame(frame.buffer_mut(), area, "queue", side, p);
}

/// The merge screen. Replaces the two content panes rather than overlaying
/// them: centered_rect is percentage-only with no max-width clamp, and an
/// overlay's Clear'd interior shows the raw terminal background instead of
/// the painted paper on a light theme. card_frame paints paper.
fn render_merge(app: &mut App, frame: &mut Frame, area: Rect) {
    let p = app.theme;
    // Size the list to its content rather than giving it every remaining row:
    // one feature under Min(6) rendered a near-full-height empty card. The card
    // costs 5 rows of chrome — two borders, the headroom row, the column header
    // and its hairline — so a row per feature on top of that.
    //
    // The detail pane takes everything the list does not, at both ends of the
    // range. On a tall terminal that stops half the screen sitting unused below
    // two fixed-height cards. On a short one it means the pane holding the plan
    // never truncates: it cannot scroll and its last line is the destructive
    // step, where the list does scroll, so squeezing the list costs nothing but
    // a smaller viewport. Below a list of 6 rows no feature fits at all, and the
    // card names the hidden count in its title rather than stealing rows the
    // plan needs.
    //
    // The reserve is a floor on the detail pane, not its height: it is the
    // detail's actual height only when the list wants every other row.
    const MERGE_DETAIL_RESERVE: u16 = 14;
    const MERGE_LIST_CHROME: usize = 5;
    let want = app
        .merge_features
        .len()
        .saturating_add(MERGE_LIST_CHROME)
        .min(u16::MAX as usize) as u16;
    let room = area.height.saturating_sub(MERGE_DETAIL_RESERVE);
    let list_height = want.min(room);
    let detail_height = area.height.saturating_sub(list_height);
    let panes =
        Layout::vertical([Constraint::Length(list_height), Constraint::Length(detail_height)])
            .split(area);

    // --- feature list ---
    let list_area = panes[0];
    let inner = Rect::new(
        list_area.x + 2,
        list_area.y + 2,
        list_area.width.saturating_sub(4),
        list_area.height.saturating_sub(3),
    );

    let header_style = Style::default().fg(p.mut_).add_modifier(Modifier::BOLD);
    let header = Row::new(vec![
        Cell::from("FEATURE").style(header_style),
        Cell::from("AHEAD").style(header_style),
        Cell::from("STATE").style(header_style),
    ])
    .bottom_margin(1);

    let rows: Vec<Row> = app
        .merge_features
        .iter()
        .map(|f| {
            let (label, color) = feature_state_cell(f, p);
            Row::new(vec![
                Cell::from(f.task.clone()).style(Style::default().fg(p.ink)),
                Cell::from(f.ahead.to_string()).style(Style::default().fg(p.mut_)),
                Cell::from(label).style(Style::default().fg(color)),
            ])
        })
        .collect();

    let mut table_state = TableState::default();
    table_state.select(Some(app.merge_selected));
    let table = Table::new(rows, [Constraint::Min(20), Constraint::Length(7), Constraint::Min(24)])
        .header(header)
        .row_highlight_style(Style::default().bg(p.wash));
    frame.render_stateful_widget(table, inner, &mut table_state);

    // A single hairline rule beneath the header, drawn into the header's
    // blank bottom-margin row — the same quiet structure the session table
    // uses instead of a table border or vertical dividers.
    // Guarded on the header's bottom-margin row actually lying inside the list
    // interior. Unguarded, a short terminal shrinks the list until rule_y falls
    // past the card and the rule paints across the detail pane's text instead —
    // Paragraph writes only the cells it has characters for, so the rule's tail
    // survives past the end of a line.
    if inner.height >= 2 {
        let rule_y = inner.y + 1;
        let buf = frame.buffer_mut();
        for x in inner.x..inner.x.saturating_add(inner.width) {
            if let Some(cell) = buf.cell_mut(ratatui::layout::Position::new(x, rule_y)) {
                cell.set_char('\u{2500}');
                cell.set_fg(p.soft);
            }
        }
    }

    // A list too short to show a single feature row would otherwise render an
    // empty card while features are pending. Name the count in the title, which
    // costs no rows and so does not compete with the plan for space.
    let hidden = if inner.height < 3 { app.merge_features.len() } else { 0 };
    let list_title = if hidden > 0 {
        format!("{} \u{b7} features ({} hidden)", app.merge_base, hidden)
    } else {
        format!("{} \u{b7} features", app.merge_base)
    };
    card_frame(frame.buffer_mut(), list_area, &list_title, p.strong, p);

    // --- detail ---
    let detail_area = panes[1];
    let title = app
        .selected_feature()
        .map(|f| f.task.clone())
        .unwrap_or_else(|| "no features".to_string());

    if let Some(f) = app.selected_feature() {
        let mut lines = vec![
            Line::from(vec![
                Span::styled("  branch    ", Style::default().fg(p.mut_)),
                Span::styled(f.branch.clone(), Style::default().fg(p.ink)),
            ]),
            Line::from(vec![
                Span::styled("  ahead     ", Style::default().fg(p.mut_)),
                Span::styled(plural(f.ahead, "commit"), Style::default().fg(p.ink)),
            ]),
        ];

        // The two facts that stop a merge but never reach the row: the row
        // shows only the FIRST blocker in gate order, so a dirty base hides
        // behind any worktree-side problem.
        let (tree_label, tree_color) = if f.wt_dirty {
            ("uncommitted changes".to_string(), p.amber)
        } else if f.untracked > 0 {
            (format!("{} untracked", plural(f.untracked, "file")), p.amber)
        } else {
            ("clean".to_string(), p.ink)
        };
        lines.push(Line::from(vec![
            Span::styled("  tree      ", Style::default().fg(p.mut_)),
            Span::styled(tree_label, Style::default().fg(tree_color)),
        ]));
        // A lock is the one blocker the ritual cannot resolve for you, and base
        // and worktree locks want different remedies, so name the side.
        let (base_label, base_color) = if f.lock == "base" {
            ("base session is live".to_string(), p.amber)
        } else if f.state == "vault-locked" {
            ("vault locked".to_string(), p.amber)
        } else if f.base_dirty {
            ("uncommitted changes".to_string(), p.amber)
        } else {
            ("clean".to_string(), p.ink)
        };
        lines.push(Line::from(vec![
            Span::styled("  base      ", Style::default().fg(p.mut_)),
            Span::styled(base_label, Style::default().fg(base_color)),
        ]));
        if f.lock == "worktree" {
            lines.push(Line::from(vec![
                Span::styled("  lock      ", Style::default().fg(p.mut_)),
                Span::styled("worktree session is live", Style::default().fg(p.amber)),
            ]));
        }

        lines.push(Line::from(""));
        lines.push(Line::from(Span::styled("  ON FINISH", Style::default().fg(p.mut_))));

        // Enter arms /finish: cs merges base + the captured feature commit in
        // a temporary detached worktree, runs the gates THERE, and fast-forwards
        // the base onto the result. Nothing is removed; retirement is a later,
        // separate verb. `ahead == 0` is the entry's own "already integrated"
        // condition (is-ancestor of base HEAD), so no merge is promised then.
        let nothing_to_merge = f.ahead == 0;
        // The whole plan is conditional: when nothing lands, the entry
        // returns before creating a checkout or running a gate.
        let (step1, step2) = if nothing_to_merge {
            (
                format!("    1  already integrated into {} \u{b7} nothing to land", app.merge_base),
                "    2  no checkout, no gates".to_string(),
            )
        } else {
            (
                format!("    1  merge {} + {} in a temp checkout \u{b7} gates there", app.merge_base, f.branch),
                format!("    2  land on {} (merge commit)", app.merge_base),
            )
        };
        lines.push(Line::from(Span::styled(step1, Style::default().fg(p.ink))));
        lines.push(Line::from(Span::styled(step2, Style::default().fg(p.ink))));
        // Two lines: Paragraph truncates rather than wraps, and a real base
        // and task name would push the verb off the tail of one line.
        lines.push(Line::from(Span::styled("    3  retire: fuse records, remove worktree + branch", Style::default().fg(p.ink))));
        lines.push(Line::from(Span::styled(
            format!("       needs the {}@{} conversation closed first", app.merge_base, f.task),
            Style::default().fg(p.mut_),
        )));
        let body = Rect::new(
            detail_area.x + 1,
            detail_area.y + 2,
            detail_area.width.saturating_sub(2),
            detail_area.height.saturating_sub(3),
        );
        frame.render_widget(Paragraph::new(lines), body);
    }

    card_frame(frame.buffer_mut(), detail_area, &title, p.strong, p);
}

/// Centre a popup of an explicit cell width, for content whose natural size is
/// known — `centered_rect`'s percentage suits a popup that should scale with
/// the terminal, which a short fixed list does not.
fn centered_cols(width: u16, height: u16, area: Rect) -> Rect {
    let width = width.min(area.width);
    let height = height.min(area.height);
    Rect {
        x: area.x + area.width.saturating_sub(width) / 2,
        y: area.y + area.height.saturating_sub(height) / 2,
        width,
        height,
    }
}

/// Columns of text a popup `percent_x` of `area` wide holds between its
/// side borders.
fn popup_columns(percent_x: u16, area: Rect) -> u16 {
    centered_rect(percent_x, 0, area).width.saturating_sub(2)
}

fn centered_rect(percent_x: u16, height: u16, area: Rect) -> Rect {
    let popup_layout = Layout::vertical([
        Constraint::Fill(1),
        Constraint::Length(height),
        Constraint::Fill(1),
    ])
    .split(area);
    Layout::horizontal([
        Constraint::Percentage((100 - percent_x) / 2),
        Constraint::Percentage(percent_x),
        Constraint::Percentage((100 - percent_x) / 2),
    ])
    .split(popup_layout[1])[1]
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Known-good blink phase: dark teal (45,212,191) lifted 45% toward white.
    const LIGHT_TEAL: Color = Color::Rgb(139, 231, 219);

    #[test]
    fn truncate_str_multibyte_boundary_does_not_panic() {
        // A 3-byte em-dash straddling the byte cutoff must not panic (naive
        // &s[..n] slicing would). truncate_str respects char boundaries.
        let s = format!("{}—tail", "a".repeat(56));
        let out = truncate_str(&s, 60);
        assert!(out.ends_with("..."));
        // Longer all-multibyte input, cut mid-run.
        let emo = "🚀".repeat(40);
        let _ = truncate_str(&emo, 30);
    }

    use crate::app::App;
    use crate::app::FeatureRow;
    use crate::session::{Liveness, Session};
    use crate::theme::Palette;
    use crate::app::Focus;
    use crossterm::event::{KeyCode, KeyEvent};
    use ratatui::backend::TestBackend;
    use ratatui::style::Color;
    use ratatui::Terminal;

    /// The queue card's top border. The word alone also matches the footer's
    /// `Tab queue` hint, which draws whether or not the card does.
    const QUEUE_CARD_TITLE: &str = "\u{256d} queue ";

    fn one_session() -> Vec<Session> {
        vec![Session {
            name: "alpha".into(),
            is_adopted: false,
            created: Some("2026-01-01 10:00".into()),
            modified: Some("2026-02-20 14:00".into()),
            modified_ts: None,
            liveness: Liveness::Dormant,
            agent_status: None,
            secrets_count: 0,
            queue_depth: 0,
            unread_mail: 0,
            git_repo: None,
            tags: Vec::new(),
            archived: false,
            vault: None,
            objective: None,
        }]
    }

    /// Two sessions — one locked, one not — for gutter-glyph assertions. Names
    /// sort "locked" before "recent" under Name/Asc, which keeps the fixture
    /// free of the time-section divider that Created/Modified sort injects.
    fn locked_and_recent_sessions() -> Vec<Session> {
        vec![
            Session {
                name: "locked".into(),
                is_adopted: false,
                created: Some("2026-01-01 10:00".into()),
                modified: Some("2026-02-20 14:00".into()),
                modified_ts: Some(std::time::SystemTime::now()),
                liveness: Liveness::Locked(123),
                agent_status: None,
                secrets_count: 0,
                queue_depth: 0,
                unread_mail: 0,
                git_repo: None,
                tags: Vec::new(),
                archived: false,
                vault: None,
                objective: None,
            },
            Session {
                name: "recent".into(),
                is_adopted: false,
                created: Some("2026-01-01 10:00".into()),
                modified: Some("2026-02-20 14:00".into()),
                modified_ts: Some(std::time::SystemTime::now()),
                liveness: Liveness::Dormant,
                agent_status: None,
                secrets_count: 0,
                queue_depth: 0,
                unread_mail: 0,
                git_repo: None,
                tags: Vec::new(),
                archived: false,
                vault: None,
                objective: None,
            },
        ]
    }

    /// Render to an in-memory buffer with the given palette and return whether
    /// any cell is painted with the light paper background.
    fn renders_with_paper_bg(palette: Palette) -> bool {
        let mut app = App::new(one_session());
        app.theme = palette;
        // Width < PREVIEW_MIN_WIDTH so the preview pane (which reads files) stays closed.
        let backend = TestBackend::new(100, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let paper = Color::Rgb(250, 247, 242);
        terminal
            .backend()
            .buffer()
            .content()
            .iter()
            .any(|cell| cell.bg == paper)
    }

    #[test]
    fn light_theme_paints_paper_canvas() {
        assert!(renders_with_paper_bg(Palette::light()));
    }

    #[test]
    fn dark_theme_leaves_canvas_unpainted() {
        // Dark uses Color::Reset for the canvas, so no paper-colored cells appear.
        assert!(!renders_with_paper_bg(Palette::dark()));
    }

    /// Render and return each buffer row as a string.
    fn render_rows() -> Vec<String> {
        use std::time::{Duration, SystemTime};
        let mut sessions = one_session();
        sessions[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(3 * 86400));
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let backend = TestBackend::new(100, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect()
    }

    #[test]
    fn unread_mail_badge_renders_with_count_when_nonzero() {
        use std::time::{Duration, SystemTime};
        let mut sessions = one_session();
        sessions[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(3 * 86400));
        sessions[0].unread_mail = 3;
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let backend = TestBackend::new(100, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let joined: String = (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(joined.contains("\u{2709}3"), "unread badge (envelope + count) should render; got:\n{joined}");
    }

    #[test]
    fn unread_mail_badge_absent_when_zero() {
        // render_rows() uses one_session(), whose unread_mail is 0.
        let joined = render_rows().join("\n");
        assert!(!joined.contains('\u{2709}'), "no envelope should render without unread mail");
    }

    #[test]
    fn no_interior_vertical_dividers() {
        // The rounded panel contributes exactly two '│' per row (its left and
        // right edges). Any third means a column divider has leaked back in —
        // the regression that sliced cells like "M│dified".
        for (y, row) in render_rows().iter().enumerate() {
            let bars = row.matches('\u{2502}').count();
            assert!(bars <= 2, "row {y} has {bars} vertical bars: {row:?}");
        }
    }

    /// Render into a buffer of the given size and return it as newline-joined rows.
    fn render_at(app: &mut App, width: u16, height: u16) -> String {
        let backend = TestBackend::new(width, height);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Render on a wide terminal (preview + Notes pane both visible) and
    /// return the buffer as newline-joined rows.
    fn render_wide(app: &mut App) -> String {
        render_at(app, 140, 30)
    }

    /// A session with a pre-populated preview cache, so the preview pane's
    /// labeled meta block renders fully without waiting on the background
    /// preview worker.
    fn preview_test_app() -> App {
        let mut sessions = one_session();
        sessions[0].name = "cs-tui-preview-meta-probe".into();
        sessions[0].git_repo = Some("hex/claude-sessions".into());
        sessions[0].liveness = Liveness::Locked(4242);
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;
        app.preview_cache.insert(
            "cs-tui-preview-meta-probe".into(),
            crate::session::SessionPreview {
                objective: Some("redesign the picker".into()),
                last_discovery: Some("council: cut braille, group".into()),
                discoveries: Vec::new(),
                memory_entries: Vec::new(),
                contributors: Vec::new(),
                subfolder_of: None,
            },
        );
        app
    }

    /// Like `preview_test_app`, but with the given tags on the session, for
    /// asserting the preview pane's tags meta row.
    fn preview_test_app_with_tags(tags: Vec<String>) -> App {
        let mut app = preview_test_app();
        app.sessions[0].tags = tags;
        app
    }

    /// Two sessions in "Today", one in "Older", default-sorted by Modified —
    /// the section-divider fixture for label/count and spacer-row assertions.
    fn sectioned_test_app() -> App {
        use std::time::{Duration, SystemTime};
        let mut today_one = one_session();
        today_one[0].name = "today-one".into();
        today_one[0].modified_ts = Some(SystemTime::now());
        let mut today_two = one_session();
        today_two[0].name = "today-two".into();
        today_two[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(3600));
        let mut older = one_session();
        older[0].name = "older-one".into();
        older[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(400 * 86400));
        let sessions = vec![
            today_one.into_iter().next().unwrap(),
            today_two.into_iter().next().unwrap(),
            older.into_iter().next().unwrap(),
        ];
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app
    }

    #[test]
    fn section_divider_shows_label_and_count() {
        // Fixture: sessions spanning two time sections while date-sorted
        // (reuse the existing section-label test fixture in this module).
        let mut app = sectioned_test_app();
        let text = render_wide(&mut app);
        assert!(
            text.contains("── Today \u{b7} 2 "),
            "divider must carry '── Today · 2 ':\n{text}"
        );
    }

    #[test]
    fn section_divider_fills_the_session_column() {
        use std::time::{Duration, SystemTime};
        let mut sessions = one_session();
        sessions[0].name = "recent-session".into();
        sessions[0].modified_ts = Some(SystemTime::now());
        let mut old = one_session();
        old[0].name = "legacy-session".into();
        old[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(400 * 86400));
        sessions.push(old.into_iter().next().unwrap());
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let out = render_at(&mut app, 140, 24);

        let today_row = out
            .lines()
            .find(|l| l.contains("Today"))
            .expect("a Today section divider should render");
        // The divider is now a long run of dashes filling the Session column,
        // not the old stubby "── Today ──" whose dash runs were length 2.
        let longest_dash_run = today_row
            .chars()
            .fold((0usize, 0usize), |(cur, max), c| {
                if c == '\u{2500}' {
                    (cur + 1, max.max(cur + 1))
                } else {
                    (0, max)
                }
            })
            .1;
        assert!(
            longest_dash_run >= 30,
            "section divider should fill the column with dashes (run={longest_dash_run}): {today_row:?}"
        );
        // The divider line is a pure rule — the session's date/age moved off it.
        // Scope the check to the table's own columns: at this width the table
        // sits beside the preview pane, and borderless the table's rows now
        // land on the same absolute terminal row as unrelated preview-pane
        // text (e.g. the "modified" meta row), which would otherwise
        // false-positive a "2026" match that has nothing to do with the divider.
        let table_width = app.table_area.width as usize;
        let today_table_slice: String = today_row.chars().take(table_width).collect();
        assert!(
            !today_table_slice.contains("2026"),
            "the divider line must carry no date/age: {today_table_slice:?}"
        );
        // ...and now sit on the session's own name line instead. Match the table
        // row by its "●" marker so we don't hit the preview pane's title, which
        // shares the same visual line in the side-by-side layout.
        let session_row = out
            .lines()
            .find(|l| l.contains("\u{25cf} recent-session"))
            .expect("the recent-session table row should render");
        assert!(
            session_row.contains("2026-01-01") && session_row.contains("now"),
            "date/age should sit on the session's own line, not the divider: {session_row:?}"
        );
    }

    #[test]
    fn section_divider_reaches_the_table_right_edge_past_meta_columns() {
        // The in-cell dash run (previous test) only ever fills the Session
        // column, because the Table clips each cell's Text to that column's
        // width. With a Queue meta column visible, the divider rule must
        // still reach past it to the table's own right edge.
        use std::time::{Duration, SystemTime};
        let mut recent = one_session();
        recent[0].name = "recent-session".into();
        recent[0].modified_ts = Some(SystemTime::now());
        recent[0].queue_depth = 2; // pulls the Queue meta column into view
        let mut old = one_session();
        old[0].name = "legacy-session".into();
        old[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(400 * 86400));
        let sessions = vec![recent.into_iter().next().unwrap(), old.into_iter().next().unwrap()];
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false; // TableOnly: the table spans the full width
        let p = app.theme;

        let backend = TestBackend::new(100, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let cell_at = |x: u16, y: u16| buf.cell(ratatui::layout::Position::new(x, y)).unwrap();
        let row_text = |y: u16| -> String {
            (0..100u16).map(|x| cell_at(x, y).symbol()).collect()
        };

        let header_row = (0..24u16)
            .map(row_text)
            .find(|r| r.contains("QUEUE"))
            .expect("QUEUE column header should render when a session has a queued task");
        // Char count, not byte offset: the header's inline legend carries
        // multibyte glyphs before QUEUE, so bytes overshoot the column.
        let queue_byte = header_row.find("QUEUE").unwrap();
        let queue_x = header_row[..queue_byte].chars().count() as u16;

        let divider_y = (0..24u16)
            .find(|&y| row_text(y).contains("── Today \u{b7}"))
            .expect("a Today section divider should render") as u16;

        // Probe well inside the Queue column's span, past where the old
        // in-cell dash run was clipped.
        let probe_x = queue_x + 2;
        let cell = cell_at(probe_x, divider_y);
        assert_eq!(
            cell.symbol(),
            "\u{2500}",
            "divider rule should reach past the Age/Queue columns at x={probe_x}, row={:?}",
            row_text(divider_y)
        );
        assert_eq!(
            cell.fg, p.soft,
            "divider rule beyond the Session column should be painted SOFT"
        );
    }

    #[test]
    fn section_divider_paint_never_escapes_the_table_bottom() {
        // A later section whose row top lands on the table's last visible
        // line carries its divider one line below that top (spacer, then
        // divider) — the Table clips that divider line, but the direct
        // buffer paint must too, or the rule lands in the footer.
        //
        // Geometry at 100×12, TableOnly: masthead rows 0-1, content pane
        // y=2 height 9, footer row 11. Data walk starts at relative y=2;
        // the "Today" section-start row (height 2) puts four plain rows at
        // relative 4-7, so the "Older" section-start row (spacer+divider+
        // name, height 3) tops at relative y=8 — the last table line. Its
        // divider's relative y=9 == bottom, one row past the table.
        use std::time::{Duration, SystemTime};
        let mut sessions = Vec::new();
        for i in 0..5u64 {
            let mut s = one_session();
            s[0].name = format!("today-{i}");
            s[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(i * 60));
            sessions.push(s.into_iter().next().unwrap());
        }
        let mut old = one_session();
        old[0].name = "older-one".into();
        old[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(400 * 86400));
        sessions.push(old.into_iter().next().unwrap());
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false;
        let p = app.theme;

        let backend = TestBackend::new(100, 12);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let footer_y = 11u16;
        let stray: Vec<u16> = (0..100u16)
            .filter(|&x| {
                let cell = buf.cell(ratatui::layout::Position::new(x, footer_y)).unwrap();
                cell.symbol() == "\u{2500}" && cell.fg == p.soft
            })
            .collect();
        assert!(
            stray.is_empty(),
            "divider rule must not be painted into the footer (soft \u{2500} at x={stray:?}): {:?}",
            (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, footer_y)).unwrap().symbol())
                .collect::<String>()
        );
    }

    #[test]
    fn portrait_terminal_stacks_list_details_and_notes() {
        // 80×50 reads as portrait, so the panes stack. At width 80 — below
        // PREVIEW_MIN_WIDTH — the side-by-side layout can't fire, so the to-do
        // card and the preview's "created" label appearing at all proves the
        // vertical split engaged. A probe name no other test seeds on disk keeps
        // the empty-queue assertion from racing the queue tests.
        let mut sessions = one_session();
        sessions[0].name = "cs-tui-stack-probe".into();
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let joined = render_at(&mut app, 80, 50);
        assert!(joined.contains(QUEUE_CARD_TITLE), "queue card title should render: {joined}");
        assert!(
            joined.contains('\u{256d}'),
            "card corners should render once the panes open: {joined}"
        );
        assert!(
            joined.contains("no queued tasks"),
            "empty queue placeholder should render: {joined}"
        );
        assert!(
            joined.contains("created"),
            "preview pane metadata should render: {joined}"
        );
    }

    #[test]
    fn wide_terminal_renders_notes_pane() {
        // The To-Do panel reads the selected session's queue live from
        // CS_SESSIONS_ROOT. Use a session name no other test seeds on disk so the
        // "no queued tasks" assertion can't race the ENV_LOCK'd queue tests (which
        // transiently point the root at temp dirs holding an "alpha" queue).
        let mut sessions = one_session();
        sessions[0].name = "cs-tui-render-probe".into();
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let joined = render_wide(&mut app);
        assert!(joined.contains(QUEUE_CARD_TITLE), "queue card title should render: {joined}");
        assert!(
            joined.contains('\u{256d}'),
            "card corners should render once the panes open: {joined}"
        );
        assert!(
            joined.contains("no queued tasks"),
            "empty queue should show placeholder: {joined}"
        );
    }

    #[test]
    fn tab_focused_notes_pane_shows_input_footer_hint() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.handle_key(KeyEvent::from(KeyCode::Tab));
        assert_eq!(app.focus, Focus::Notes);
        let joined = render_wide(&mut app);
        assert!(
            joined.contains("Enter add"),
            "footer should show the Notes-focused hint: {joined}"
        );
    }

    #[test]
    fn todo_card_side_border_brightens_when_notes_pane_focused() {
        let p = Palette::dark();

        // Renders at render_wide's dimensions, but returns the raw buffer
        // (not the joined string) so side-border cell fg can be inspected.
        let render_and_find_todo_side = |app: &mut App| -> (Color, Color) {
            let backend = TestBackend::new(140, 30);
            let mut terminal = Terminal::new(backend).unwrap();
            terminal.draw(|frame| render(app, frame)).unwrap();
            let buf = terminal.backend().buffer().clone();
            let mut coords = None;
            for y in 0..buf.area.height {
                let cells: Vec<String> = (0..buf.area.width)
                    .map(|x| {
                        buf.cell(ratatui::layout::Position::new(x, y))
                            .unwrap()
                            .symbol()
                            .to_string()
                    })
                    .collect();
                if cells.concat().contains(QUEUE_CARD_TITLE) {
                    let left = cells.iter().position(|s| s == "\u{256d}").unwrap() as u16;
                    let right = cells.iter().rposition(|s| s == "\u{256e}").unwrap() as u16;
                    coords = Some((left, right, y + 1));
                    break;
                }
            }
            let (left_x, right_x, side_y) =
                coords.expect("queue card top border should render");
            let left_fg = buf
                .cell(ratatui::layout::Position::new(left_x, side_y))
                .unwrap()
                .fg;
            let right_fg = buf
                .cell(ratatui::layout::Position::new(right_x, side_y))
                .unwrap()
                .fg;
            (left_fg, right_fg)
        };

        let mut app = App::new(one_session());
        app.theme = p;
        let (left, right) = render_and_find_todo_side(&mut app);
        assert_eq!(left, p.soft, "unfocused queue card side border should be SOFT");
        assert_eq!(right, p.soft, "unfocused queue card side border should be SOFT");

        app.focus = Focus::Notes;
        let (left, right) = render_and_find_todo_side(&mut app);
        assert_eq!(left, p.strong, "focused queue card side border should brighten to STRONG");
        assert_eq!(right, p.strong, "focused queue card side border should brighten to STRONG");
    }

    #[test]
    fn header_uses_age_and_created_is_date_only() {
        let rows = render_rows();
        let joined = rows.join("\n");
        assert!(joined.contains("AGE"), "header should label the column 'AGE'");
        assert!(joined.contains("CREATED"), "header keeps 'CREATED'");
        assert!(
            joined.contains("2026-01-01"),
            "created date should render: {joined}"
        );
        assert!(
            !joined.contains("2026-01-01 10:00"),
            "created cell must drop the time component"
        );
        assert!(joined.contains("3d"), "modified should render as relative age");
    }

    #[test]
    fn todo_column_renders_when_a_session_has_queued_tasks() {
        use std::time::{Duration, SystemTime};
        let mut sessions = one_session();
        sessions[0].queue_depth = 3;
        sessions[0].modified_ts = Some(SystemTime::now() - Duration::from_secs(3 * 86400));
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        // Width 100 < PREVIEW_MIN_WIDTH keeps the To-Do panel closed, so the only
        // "QUEUE" text in the buffer comes from the table column under test.
        let backend = TestBackend::new(100, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let joined: String = (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(joined.contains("QUEUE"), "QUEUE column header should render: {joined}");
        assert!(
            joined.contains("\u{25b0}\u{25b0}\u{25b1}\u{25b1} 3"),
            "queue cell should show the qbar meter and count: {joined}"
        );
    }

    #[test]
    fn todo_column_hidden_when_no_session_has_queued_tasks() {
        // render_rows() uses one_session() (queue_depth 0) at width 100 (no panel),
        // so "QUEUE" must not appear anywhere.
        let joined = render_rows().join("\n");
        assert!(
            !joined.contains("QUEUE"),
            "QUEUE column is hidden when no session has queued tasks: {joined}"
        );
    }

    fn notice() -> crate::session::UpdateNotice {
        crate::session::UpdateNotice {
            version: "2026.8.0".to_string(),
            notes: vec![
                ("2026.8.0".to_string(), "voice skill and queue fixes".to_string()),
                ("+".to_string(), "\u{2026} and 3 earlier versions".to_string()),
            ],
        }
    }

    #[test]
    fn update_badge_renders_only_when_a_newer_version_is_cached() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        let joined = render_wide(&mut app);
        assert!(!joined.contains("C:changelog"), "no badge without a notice");

        app.update_notice = Some(notice());
        let joined = render_wide(&mut app);
        assert!(
            joined.contains("v2026.8.0 available") && joined.contains("C:changelog"),
            "badge should name the version and the key: {joined}"
        );
    }

    #[test]
    fn changelog_overlay_opens_on_key_and_closes_on_esc() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.update_notice = Some(notice());

        // 'C' opens the overlay; the notes and the update hint render.
        app.handle_key(KeyEvent::from(KeyCode::Char('C')));
        assert_eq!(app.mode, Mode::Changelog);
        let joined = render_wide(&mut app);
        assert!(
            joined.contains("voice skill and queue fixes"),
            "note summary should render: {joined}"
        );
        assert!(joined.contains("and 3 earlier versions"), "overflow line renders dim");
        assert!(joined.contains("cs -update"), "update instruction renders");

        app.handle_key(KeyEvent::from(KeyCode::Esc));
        assert_eq!(app.mode, Mode::Normal);
    }

    #[test]
    fn changelog_key_is_inert_without_a_notice() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.handle_key(KeyEvent::from(KeyCode::Char('C')));
        assert_eq!(app.mode, Mode::Normal);
    }

    #[test]
    fn legend_overlay_opens_on_question_mark_and_explains_the_gutter() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();

        let joined = render_wide(&mut app);
        assert!(joined.contains("?"), "footer should advertise the legend key");
        assert!(joined.contains("Tab queue"), "footer should name the queue pane's key: {joined}");
        assert!(!joined.contains("recency dot"), "legend hidden until asked for");

        app.handle_key(KeyEvent::from(KeyCode::Char('?')));
        assert_eq!(app.mode, Mode::Legend);
        let joined = render_wide(&mut app);
        for label in ["recency dot", "pid or heartbeat", "marked with Space", "stored secrets", "archived", "in place of the recency dot", "queue pane"] {
            assert!(joined.contains(label), "legend should explain {label}: {joined}");
        }

        app.handle_key(KeyEvent::from(KeyCode::Esc));
        assert_eq!(app.mode, Mode::Normal);
    }

    #[test]
    fn draining_queue_marks_only_the_first_task_as_working() {
        use crate::session::test_root;
        let tmp = std::env::temp_dir().join(format!("cs-ui-working-{}", std::process::id()));
        let name = "solo-working";
        let local = tmp.join(name).join(".cs/local");
        std::fs::create_dir_all(&local).unwrap();
        let qdir = local.join("queue");
        std::fs::create_dir_all(&qdir).unwrap();
        std::fs::write(qdir.join("0000000001-a"), "first queued task\n").unwrap();
        std::fs::write(qdir.join("0000000002-b"), "second queued task\n").unwrap();
        let _guard = test_root::scoped(tmp.clone());

        let mut sessions = one_session();
        sessions[0].name = name.to_string();
        sessions[0].queue_depth = 2;
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;

        // Idle queue: no working marker anywhere.
        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let joined: String = (0..buf.area.height)
            .map(|y| (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect::<String>() + "\n")
            .collect();
        assert!(
            !joined.contains('\u{25b6}'),
            "no working marker while the queue is idle: {joined}"
        );

        // Draining: the first task's row carries the marker, the second does not.
        std::fs::write(local.join("queue.state"), "draining\n").unwrap();
        let rows = rows_at(&mut app, 90, 40);
        let first_row = rows.iter().find(|r| r.contains("first queued task")).unwrap();
        assert!(
            first_row.contains('\u{25b6}'),
            "the in-flight task should carry the working marker: {first_row}"
        );
        let second_row = rows.iter().find(|r| r.contains("second queued task")).unwrap();
        assert!(
            !second_row.contains('\u{25b6}'),
            "waiting tasks must not carry the marker: {second_row}"
        );
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn preview_pane_content_is_padded_from_the_border() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 90, 40);

        // Horizontal padding: the "created" meta label sits one clear column
        // inside the card's left border instead of touching it.
        let created_row = rows
            .iter()
            .find(|r| r.contains("created"))
            .expect("preview meta rows should render");
        let border_x = created_row
            .chars()
            .position(|c| c == '\u{2502}')
            .expect("the meta row should start at the card border");
        let after_border: String = created_row.chars().skip(border_x + 1).take(2).collect();
        assert_eq!(
            after_border, "  ",
            "content should sit two clear columns inside the left border: {created_row:?}"
        );

        // Vertical headroom: the first row under the card's title border is
        // blank, so the session name does not press against the frame.
        let title_y = rows
            .iter()
            .position(|r| r.contains("preview"))
            .expect("preview card title should render");
        let headroom: String = rows[title_y + 1]
            .chars()
            .filter(|c| c.is_alphanumeric())
            .collect();
        assert!(
            headroom.is_empty(),
            "row under the preview title should be blank, got: {:?}",
            rows[title_y + 1]
        );
    }

    #[test]
    fn wide_header_carries_the_symbol_legend_between_session_and_created() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 200, 50);

        let header = rows
            .iter()
            .find(|r| r.contains("SESSION"))
            .expect("table header should render");
        for label in ["activity", "marked", "archived"] {
            assert!(header.contains(label), "header legend should name {label}: {header:?}");
        }
        assert!(
            header.contains("\u{25a0} live"),
            "the lock square should be keyed as live: {header:?}"
        );
        assert!(
            !header.contains("\u{2500} archived"),
            "archived must not advertise a dash glyph rows never render: {header:?}"
        );
        let s = header.find("SESSION").unwrap();
        let l = header.find("activity").unwrap();
        let c = header.find("CREATED").unwrap();
        assert!(
            s < l && l < c,
            "the legend should sit between SESSION and CREATED: {header:?}"
        );
        // Left-aligned: the legend starts a fixed gap after the SESSION
        // label instead of being pushed toward CREATED.
        let s_col = header[..s].chars().count();
        let l_col = header[..l].chars().count();
        assert!(
            l_col - s_col <= "SESSION".len() + 8,
            "the legend should hug SESSION (label col {s_col}, legend col {l_col}): {header:?}"
        );
    }

    #[test]
    fn preview_state_uses_the_lock_square_and_grey_dormant() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;
        // Freshly modified: the state dot must mirror the row's green heat.
        app.sessions[0].modified_ts = Some(std::time::SystemTime::now());
        let p = app.theme;

        // Cell-level color asserts below need the buffer, not just row text.
        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let rows: Vec<String> = (0..buf.area.height)
            .map(|y| (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect())
            .collect();

        // An unlocked session's state reads "dormant" in the dormant grey,
        // never teal — teal is reserved for liveness.
        let y = rows
            .iter()
            .position(|r| r.contains("dormant"))
            .expect("preview state row should render") as u16;
        // Same vocabulary as the list: the state line carries the legend's
        // dot glyph, not a bare word.
        assert!(
            rows[y as usize].contains("\u{25cf} dormant"),
            "state line should read '● dormant': {:?}",
            rows[y as usize]
        );
        let x = rows[y as usize]
            .chars()
            .collect::<Vec<_>>()
            .windows(7)
            .position(|w| w.iter().collect::<String>() == "dormant")
            .unwrap() as u16;
        let fg = buf[(x, y)].fg;
        assert_ne!(fg, p.teal, "dormant must not borrow the liveness teal");
        assert_eq!(fg, p.comment, "the dormant word stays in the state grey");
        // The dot two columns left of the word mirrors the row's heat colour.
        let dot_fg = buf[(x - 2, y)].fg;
        assert_eq!(dot_fg, p.green, "the state dot mirrors the row's heat dot");
    }

    #[test]
    fn heartbeat_live_session_gets_the_square_and_heartbeat_state() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;
        // Live via statusline heartbeat, but no cs lock and no PID.
        app.sessions[0].liveness = Liveness::Heartbeat;
        let p = app.theme;

        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let rows: Vec<String> = (0..buf.area.height)
            .map(|y| (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect())
            .collect();

        // The preview names the state honestly: live, but not cs-locked.
        assert!(
            rows.iter().any(|r| r.contains("\u{25a0} live \u{b7} heartbeat")),
            "preview should read '■ live · heartbeat' for a heartbeat-live session"
        );
        // The gutter carries the live square, teal like every liveness surface.
        let row_y = rows
            .iter()
            .position(|r| r.contains(app.sessions[0].name.as_str()) && !r.contains("SESSION"))
            .expect("session row should render") as u16;
        let gutter_x = app.table_area.x + SELECT_WIDTH;
        let cell = &buf[(gutter_x, row_y)];
        assert_eq!(cell.symbol(), "\u{25a0}", "heartbeat-live row shows the live square");
        assert!(
            cell.fg == p.teal || cell.fg == LIGHT_TEAL,
            "the square stays in the teal liveness phases, got {:?}",
            cell.fg
        );
    }

    /// Render into a fresh width x height terminal and return the buffer as
    /// one string per row.
    fn rows_at(app: &mut App, width: u16, height: u16) -> Vec<String> {
        let backend = TestBackend::new(width, height);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        (0..buf.area.height)
            .map(|y| (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect())
            .collect()
    }

    fn worktree_fixture() -> Vec<crate::session::Session> {
        use std::time::{Duration, SystemTime};
        let mut sessions = one_session();
        sessions[0].name = "snip".into();
        sessions[0].modified_ts = Some(SystemTime::now());
        let mut task = one_session().remove(0);
        task.name = "snip@test".into();
        // Older than the base: without section inheritance this row would
        // open a divider of its own once attached.
        task.modified_ts = Some(SystemTime::now() - Duration::from_secs(30 * 3600));
        let mut other = one_session().remove(0);
        other.name = "zzz-later".into();
        other.modified_ts = Some(SystemTime::now() - Duration::from_secs(5 * 3600));
        sessions.push(task);
        sessions.push(other);
        sessions
    }

    #[test]
    fn worktree_rows_nest_under_their_base_without_the_base_name() {
        use std::time::{Duration, SystemTime};
        let mut sessions = worktree_fixture();
        let mut beta = one_session().remove(0);
        beta.name = "snip@beta".into();
        beta.modified_ts = Some(SystemTime::now() - Duration::from_secs(40 * 3600));
        sessions.push(beta);
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false;

        // Flat age order would be snip, zzz-later, snip@test, snip@beta; the
        // attach pass pulls both tasks directly under their base, in order.
        let names: Vec<&str> =
            app.filtered.iter().map(|&i| app.sessions[i].name.as_str()).collect();
        assert_eq!(
            names,
            ["snip", "snip@test", "snip@beta", "zzz-later"],
            "worktrees should attach under their base"
        );

        let rows = rows_at(&mut app, 100, 30);

        // Tree connectors put the status marker directly in front of the
        // name: ├─ while siblings follow, └─ on the last child.
        let task_row = rows
            .iter()
            .find(|r| r.contains("@test"))
            .expect("the worktree row should render");
        assert!(
            task_row.contains("\u{251c}\u{2500} \u{25cf} @test"),
            "first child carries the continuing connector: {task_row:?}"
        );
        let beta_row = rows
            .iter()
            .find(|r| r.contains("@beta"))
            .expect("the second worktree row should render");
        assert!(
            beta_row.contains("\u{2514}\u{2500} \u{25cf} @beta"),
            "last child carries the closing connector: {beta_row:?}"
        );
        assert!(
            !task_row.contains("snip@test"),
            "attached worktree must not repeat the base name: {task_row:?}"
        );
        // Section inheritance: the 30h-old task stays inside the base's
        // Today group instead of opening a Yesterday divider.
        assert!(
            !rows.iter().any(|r| r.contains("Yesterday")),
            "an attached worktree must not split its base's section"
        );
    }

    #[test]
    fn searching_shows_worktrees_flat_with_full_names() {
        let mut app = App::new(worktree_fixture());
        app.theme = Palette::dark();
        app.show_preview = false;
        for c in "snip".chars() {
            app.search_input.insert(c);
        }
        app.apply_filter_and_sort();

        assert!(
            app.attached_worktrees.is_empty(),
            "search keeps the flat order for honest fuzzy highlighting"
        );

        let rows = rows_at(&mut app, 100, 30);
        assert!(
            rows.iter().any(|r| r.contains("snip@test")),
            "search results show the full worktree name"
        );
    }

    #[test]
    fn preview_names_worktree_lineage_on_both_sides() {
        let mut app = App::new(worktree_fixture());
        app.theme = Palette::dark();
        app.show_preview = true;

        // Base selected (row 0): the preview lists its task worktrees.
        let backend = TestBackend::new(200, 50);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let text: String = (0..buf.area.height)
            .flat_map(|y| (0..buf.area.width).map(move |x| (x, y)))
            .map(|(x, y)| buf[(x, y)].symbol().to_string())
            .collect();
        assert!(text.contains("features"), "base preview lists its worktrees");
        assert!(text.contains("@test"), "base preview names the feature");

        // Task selected (row 1 after attach): the preview names its base.
        app.table_state.select(Some(1));
        let backend = TestBackend::new(200, 50);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let text: String = (0..buf.area.height)
            .flat_map(|y| (0..buf.area.width).map(move |x| (x, y)))
            .map(|(x, y)| buf[(x, y)].symbol().to_string())
            .collect();
        assert!(
            text.contains("worktree") && text.contains("off snip"),
            "task preview names its base session"
        );
    }

    #[test]
    fn narrow_header_omits_the_inline_legend() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 60, 50);

        let header = rows
            .iter()
            .find(|r| r.contains("SESSION"))
            .expect("table header should render");
        assert!(
            !header.contains("activity"),
            "a narrow header has no room for the legend: {header:?}"
        );
    }

    #[test]
    fn todo_pane_content_is_padded_from_the_border() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 90, 40);

        // Horizontal padding: the input placeholder sits two clear columns
        // inside the card's left border, matching the preview pane.
        let input_row = rows
            .iter()
            .find(|r| r.contains("Tab to add"))
            .expect("queue input placeholder should render");
        let border_x = input_row
            .chars()
            .position(|c| c == '\u{2502}')
            .expect("the input row should start at the card border");
        let after_border: String = input_row.chars().skip(border_x + 1).take(2).collect();
        assert_eq!(
            after_border, "  ",
            "queue content should sit two clear columns inside the left border: {input_row:?}"
        );

        // Vertical headroom: the row under the to-do title is blank.
        let title_y = rows
            .iter()
            .position(|r| r.contains(QUEUE_CARD_TITLE))
            .expect("queue card title should render");
        let headroom: String = rows[title_y + 1]
            .chars()
            .filter(|c| c.is_alphanumeric())
            .collect();
        assert!(
            headroom.is_empty(),
            "row under the queue title should be blank, got: {:?}",
            rows[title_y + 1]
        );
    }

    #[test]
    fn stacked_list_is_shorter_than_the_preview_pane() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 80, 50);

        let y_preview = rows
            .iter()
            .position(|r| r.contains("preview"))
            .expect("preview card should render in stacked layout");
        let y_todo = rows
            .iter()
            .position(|r| r.contains(QUEUE_CARD_TITLE))
            .expect("queue card should render in stacked layout");
        let list_rows = y_preview.saturating_sub(2); // content starts under the 2-row masthead
        let preview_rows = y_todo - y_preview;
        assert!(
            list_rows < preview_rows,
            "the listing ({list_rows} rows) should give up height to the preview pane ({preview_rows} rows)"
        );
    }

    #[test]
    fn side_by_side_gives_the_panes_more_width_than_the_table() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.show_preview = true;

        let rows = rows_at(&mut app, 200, 50);

        let title_row = rows
            .iter()
            .find(|r| r.contains("preview"))
            .expect("preview card should render in side-by-side layout");
        let byte = title_row.find("preview").unwrap();
        let col = title_row[..byte].chars().count();
        assert!(
            col < 100,
            "the panes column should start left of the midline (preview title at col {col})"
        );
    }

    #[test]
    fn long_task_wraps_to_show_its_full_text() {
        use crate::session::test_root;
        let tmp = std::env::temp_dir().join(format!("cs-ui-longtask-{}", std::process::id()));
        let name = "solo-long";
        let local = tmp.join(name).join(".cs/local");
        std::fs::create_dir_all(&local).unwrap();
        let long = "Refactor the preview worker so that the contributor git walk is bounded by a date window";
        let qdir = local.join("queue");
        std::fs::create_dir_all(&qdir).unwrap();
        std::fs::write(qdir.join("0000000001-a"), format!("{}\n", long)).unwrap();
        let _guard = test_root::scoped(tmp.clone());

        let mut sessions = one_session();
        sessions[0].name = name.to_string();
        sessions[0].queue_depth = 1;
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;
        app.focus = Focus::Notes;
        app.notes_focus = NotesFocus::List;

        // Wide + tall enough to force the stacked layout (panes visible).
        let rows = rows_at(&mut app, 90, 40);
        // The task wraps: its head renders on one row, its tail on a later row,
        // and no ellipsis truncates it.
        let head_y = rows
            .iter()
            .position(|r| r.contains("Refactor"))
            .expect("the long task's first row should render");
        assert!(
            !rows[head_y].contains('\u{2026}'),
            "a wrapped task row must not carry a truncation ellipsis: {}",
            rows[head_y]
        );
        let tail_y = rows
            .iter()
            .position(|r| r.contains("window"))
            .expect("the task's tail must render somewhere (full text shown)");
        assert!(
            tail_y > head_y,
            "the tail continues on a later row (wrap), head at {head_y}, tail at {tail_y}"
        );
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn top_input_wraps_overflowing_text_and_keeps_cursor_visible() {
        use crate::session::test_root;
        let tmp = std::env::temp_dir().join(format!("cs-ui-inputwin-{}", std::process::id()));
        let name = "solo-input";
        std::fs::create_dir_all(tmp.join(name).join(".cs/local")).unwrap();
        let _guard = test_root::scoped(tmp.clone());

        let mut sessions = one_session();
        sessions[0].name = name.to_string();
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;
        app.focus = Focus::Notes;
        app.notes_focus = NotesFocus::Input;
        // Type a string far wider than any pane column count.
        for c in "the quick brown fox jumps over the lazy dog and then keeps on running far past the visible right edge of this narrow input field and onward zzz".chars() {
            app.handle_key(KeyEvent::from(KeyCode::Char(c)));
        }

        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let joined: String = (0..buf.area.height)
            .flat_map(|y| (0..buf.area.width).map(move |x| (x, y)))
            .map(|(x, y)| buf[(x, y)].symbol().to_string())
            .collect();
        // The input wraps instead of windowing: the block cursor is on screen,
        // the tail nearest the cursor is shown, AND the head is still visible
        // on an earlier wrapped row.
        assert!(joined.contains('\u{2588}'), "block cursor must be visible");
        assert!(joined.contains("zzz"), "the tail nearest the cursor is shown");
        assert!(
            joined.contains("the quick brown"),
            "the head stays visible on a wrapped row instead of scrolling off"
        );
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn editing_row_text_is_italic_but_number_is_not() {
        use crate::session::test_root;
        use ratatui::style::Modifier;
        let tmp = std::env::temp_dir().join(format!("cs-ui-italic-{}", std::process::id()));
        let name = "solo-italic";
        let local = tmp.join(name).join(".cs/local");
        std::fs::create_dir_all(&local).unwrap();
        let qdir = local.join("queue");
        std::fs::create_dir_all(&qdir).unwrap();
        std::fs::write(qdir.join("0000000001-a"), "alpha task\n").unwrap();
        std::fs::write(qdir.join("0000000002-b"), "beta task\n").unwrap();
        let _guard = test_root::scoped(tmp.clone());

        let mut sessions = one_session();
        sessions[0].name = name.to_string();
        sessions[0].queue_depth = 2;
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;
        app.focus = Focus::Notes;
        app.notes_focus = NotesFocus::List;
        app.handle_key(KeyEvent::from(KeyCode::Char('e'))); // edit row 0

        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();

        // Find a cell of the task text ('a' from "alpha") and a cell of the number
        // ('1' from "1.") on the edited row; text italic, number not.
        let mut saw_italic_text = false;
        let mut saw_upright_number = false;
        for y in 0..buf.area.height {
            for x in 0..buf.area.width {
                let cell = &buf[(x, y)];
                if cell.symbol() == "l" && cell.modifier.contains(Modifier::ITALIC) {
                    saw_italic_text = true;
                }
                if cell.symbol() == "1" && !cell.modifier.contains(Modifier::ITALIC) {
                    saw_upright_number = true;
                }
            }
        }
        assert!(saw_italic_text, "edited task text should be italic");
        assert!(saw_upright_number, "the row number should stay upright");
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn task_rows_are_padded_but_the_rule_is_full_bleed() {
        use crate::session::test_root;
        let tmp = std::env::temp_dir().join(format!("cs-ui-pad-{}", std::process::id()));
        let name = "solo-pad";
        let local = tmp.join(name).join(".cs/local");
        std::fs::create_dir_all(&local).unwrap();
        let qdir = local.join("queue");
        std::fs::create_dir_all(&qdir).unwrap();
        std::fs::write(qdir.join("0000000001-a"), "one\n").unwrap();
        std::fs::write(qdir.join("0000000002-b"), "two\n").unwrap();
        let _guard = test_root::scoped(tmp.clone());

        let mut sessions = one_session();
        sessions[0].name = name.to_string();
        sessions[0].queue_depth = 2;
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = true;
        app.focus = Focus::Notes;
        app.notes_focus = NotesFocus::List;

        let backend = TestBackend::new(90, 40);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();

        // Locate the To-Do pane's left border column on the row holding "1." and on
        // the rule row; assert the cell just inside the border is blank on the task
        // row (padding) and a horizontal line on the rule row (full-bleed).
        // (Scan for the row containing "1." — its inner-left cell must be a space.)
        let mut padded_ok = false;
        for y in 0..buf.area.height {
            let line: String = (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect();
            if let Some(bpos) = line.find("│") {
                // cell right after a left border on a task row
                if line[bpos..].contains("1.") && line[bpos..].contains("one") {
                    let inner_x = bpos + "│".len();
                    if line[inner_x..].starts_with(' ') {
                        padded_ok = true;
                    }
                }
            }
        }
        assert!(padded_ok, "task row should have a blank padding column after the border");

        // The other half of the contract: the To-Do separator rule stays
        // full-bleed. It is the row directly below the input line, and its first
        // cell inside the border must be the rule glyph, not a padding space — so
        // a regression that padded every row (e.g. moving the inset into the
        // shared layout) would flip this to a space and fail here.
        let mut rule_full_bleed = false;
        for y in 0..buf.area.height {
            let line: String = (0..buf.area.width).map(|x| buf[(x, y)].symbol()).collect();
            if line.contains("Tab to add a task") {
                let ry = y + 1;
                let rule: String = (0..buf.area.width).map(|x| buf[(x, ry)].symbol()).collect();
                if let Some(bpos) = rule.find("│") {
                    let inner_x = bpos + "│".len();
                    rule_full_bleed = rule[inner_x..].starts_with('─');
                }
            }
        }
        assert!(rule_full_bleed, "the To-Do separator rule should touch the border with no padding column");
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[test]
    fn portrait_area_chooses_stacked_layout() {
        // 80×50 reads as taller than wide once the ~2:1 cell shape is accounted
        // for (2*50 = 100 > 80), and clears the min-size floors, so the panes
        // stack vertically.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 80, 50), true),
            PaneLayout::Stacked
        );
    }

    #[test]
    fn wide_landscape_area_chooses_side_by_side() {
        // 200×50 is clearly wider than tall (2*50 = 100 < 200) and past the
        // side-by-side width floor.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 200, 50), true),
            PaneLayout::SideBySide
        );
    }

    #[test]
    fn wide_and_tall_area_still_stacks() {
        // Even a roomy window stacks when it reads as portrait: 150×90 clears the
        // side-by-side width but 2*90 = 180 > 150, so vertical space wins.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 150, 90), true),
            PaneLayout::Stacked
        );
    }

    #[test]
    fn short_narrow_area_falls_back_to_table_only() {
        // 80×22 is one row below STACK_MIN_HEIGHT and nowhere near wide
        // enough for side-by-side.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 80, 22), true),
            PaneLayout::TableOnly
        );
    }

    #[test]
    fn stacked_layout_floor_accounts_for_masthead_and_footer_rows() {
        // choose_layout sees the content pane after the 2-row masthead and
        // 1-row footer are already carved off the terminal — not the raw
        // terminal height. STACK_MIN_HEIGHT is sized against that content
        // pane, so the terminal-height floor for entering Stacked layout is
        // 3 rows higher than STACK_MIN_HEIGHT itself: 26 total rows.
        let has_card_corner = |text: &str| text.contains('\u{256d}');

        let probe_session = |name: &str| {
            let mut s = one_session();
            s[0].name = name.into();
            s
        };

        let mut app = App::new(probe_session("cs-tui-floor-probe-26"));
        app.theme = Palette::dark();
        let stacked = render_at(&mut app, 80, 26);
        assert!(
            has_card_corner(&stacked),
            "26 terminal rows should clear the stacked-layout floor: {stacked}"
        );

        let mut app = App::new(probe_session("cs-tui-floor-probe-25"));
        app.theme = Palette::dark();
        let not_stacked = render_at(&mut app, 80, 25);
        assert!(
            !has_card_corner(&not_stacked),
            "25 terminal rows should stay below the stacked-layout floor: {not_stacked}"
        );
    }

    #[test]
    fn landscape_area_too_narrow_for_side_by_side_stacks() {
        // 100×29 reads as landscape (2*29 = 58 < 100) so it cannot sit the panes
        // beside a table at this width, but 29 rows is ample to stack all three.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 100, 29), true),
            PaneLayout::Stacked
        );
    }

    #[test]
    fn landscape_area_wide_enough_to_stack_but_too_short_is_table_only() {
        // 100×20 clears the stack width floor but not the height floor: three
        // panes in 20 rows leaves the To-Do pane below its border+input+rule+row
        // minimum, so the table takes the whole area instead.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 100, 20), true),
            PaneLayout::TableOnly
        );
    }

    #[test]
    fn narrow_tall_area_is_rejected_by_the_width_floor() {
        // 30×50 reads as portrait (2*50 > 30) but is too narrow for three usable
        // panes, so the width floor sends it to the table alone rather than a
        // cramped stack.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 30, 50), true),
            PaneLayout::TableOnly
        );
    }

    #[test]
    fn preview_disabled_forces_table_only_regardless_of_shape() {
        // A portrait window that would otherwise stack shows the table alone when
        // the detail panes are toggled off.
        assert_eq!(
            choose_layout(Rect::new(0, 0, 80, 50), false),
            PaneLayout::TableOnly
        );
    }

    #[test]
    fn masthead_shows_brand_counts_and_sort() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        let text = render_wide(&mut app);
        assert!(text.contains("cs-tui"), "masthead brand missing:\n{text}");
        assert!(text.contains("sessions"), "session count missing:\n{text}");
        assert!(text.contains("live"), "live count missing:\n{text}");
        assert!(text.contains("sorted by"), "sort readout missing:\n{text}");
    }

    #[test]
    fn masthead_live_count_only_reads_teal_when_someone_is_live() {
        // masthead_shows_brand_counts_and_sort (above) only checks that the
        // word "live" is present — exactly the check that missed a real bug
        // where the span painted the liveness teal even at live == 0. Pin
        // the cell's actual fg in both directions instead.
        let live_span_fg = |sessions: Vec<Session>| -> Color {
            let mut app = App::new(sessions);
            app.theme = Palette::dark();
            let backend = TestBackend::new(100, 24);
            let mut term = Terminal::new(backend).unwrap();
            term.draw(|f| render(&mut app, f)).unwrap();
            let buf = term.backend().buffer().clone();
            let row: Vec<char> = (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, 0)).unwrap().symbol())
                .collect::<String>()
                .chars()
                .collect();
            let x = row
                .windows(4)
                .position(|w| w.iter().collect::<String>() == "live")
                .expect("masthead should show the live count") as u16;
            buf.cell(ratatui::layout::Position::new(x, 0)).unwrap().fg
        };

        let p = Palette::dark();
        assert_eq!(
            live_span_fg(one_session()),
            p.mut_,
            "zero live sessions must not borrow the liveness teal"
        );
        assert_eq!(
            live_span_fg(locked_and_recent_sessions()),
            p.teal,
            "a live session should read teal"
        );
    }

    #[test]
    fn masthead_count_uses_all_sessions_not_the_filtered_set() {
        // A narrowing search should not shrink the masthead's session count —
        // it reads app.sessions (the full roster), not app.filtered.
        let mut sessions = one_session();
        for name in ["beta-session", "gamma-session"] {
            sessions.push(Session {
                name: name.into(),
                is_adopted: false,
                created: Some("2026-01-01 10:00".into()),
                modified: Some("2026-02-20 14:00".into()),
                modified_ts: None,
                liveness: Liveness::Dormant,
                agent_status: None,
                secrets_count: 0,
                queue_depth: 0,
                unread_mail: 0,
                git_repo: None,
                tags: Vec::new(),
                archived: false,
                vault: None,
                objective: None,
            });
        }
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.search_input.set("alpha");
        app.apply_filter_and_sort();
        assert_eq!(app.filtered.len(), 1, "search should narrow the visible rows");
        assert_eq!(app.sessions.len(), 3);
        let text = render_wide(&mut app);
        assert!(
            text.contains("3 sessions"),
            "masthead should show the all-sessions count, not the filtered count: {text}"
        );
    }

    #[test]
    fn masthead_rule_spans_width_with_hero_ramp() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        // Render into a TestBackend and inspect row 1 directly.
        let backend = TestBackend::new(80, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();
        let first = buf.cell(ratatui::layout::Position::new(0, 1)).unwrap();
        let last = buf.cell(ratatui::layout::Position::new(79, 1)).unwrap();
        assert_eq!(first.symbol(), "\u{2501}");
        assert_eq!(last.symbol(), "\u{2501}");
        assert_ne!(first.fg, last.fg, "rule must be a ramp, not one color");
    }

    #[test]
    fn footer_styles_keys_and_right_aligns_version() {
        let _env = VERSION_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        std::env::set_var("CS_VERSION", "9.9.9");
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        let text = render_wide(&mut app);
        std::env::remove_var("CS_VERSION");
        assert!(text.contains("q quit"), "key hints missing:\n{text}");
        assert!(text.contains("9.9.9"), "version missing from footer:\n{text}");
        // 140 cols is wide enough for the full hint line plus the version
        // with room to spare, so the version should sit flush against the
        // row's right edge, not just somewhere in the row.
        let footer_row = text.lines().last().unwrap();
        assert!(
            footer_row.ends_with("v9.9.9"),
            "version should be right-aligned to the footer's last column: {footer_row:?}"
        );
        assert!(
            footer_row.contains("1-6 sort"),
            "full hint line should render intact at 140 cols: {footer_row:?}"
        );
    }

    #[test]
    fn qbar_fill_levels() {
        assert_eq!(qbar(0), "\u{25b1}\u{25b1}\u{25b1}\u{25b1}");
        assert_eq!(qbar(1), "\u{25b0}\u{25b1}\u{25b1}\u{25b1}");
        assert_eq!(qbar(3), "\u{25b0}\u{25b0}\u{25b1}\u{25b1}");
        assert_eq!(qbar(5), "\u{25b0}\u{25b0}\u{25b0}\u{25b1}");
        assert_eq!(qbar(9), "\u{25b0}\u{25b0}\u{25b0}\u{25b0}");
    }

    #[test]
    fn queue_digit_uses_mut_not_the_bar_color() {
        // The queue-depth number is a count, not the meter itself — it should
        // read as MUT text beside the depth-colored ▰▱ bar, not ride the same
        // accent color the bar uses.
        let mut sessions = one_session();
        sessions[0].name = "queue-probe".into();
        sessions[0].queue_depth = 5; // > 3 => bar color is RUST
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false;
        let p = app.theme;
        let backend = TestBackend::new(100, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let row_text = |y: u16| -> String {
            (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                .collect()
        };
        let session_y = (0..24u16)
            .find(|&y| row_text(y).contains("queue-probe"))
            .expect("the session row should render");
        let bar_x = (0..100u16)
            .find(|&x| {
                buf.cell(ratatui::layout::Position::new(x, session_y)).unwrap().symbol() == "\u{25b0}"
            })
            .expect("the queue bar should render on the session's row");
        let digit_x = (0..100u16)
            .find(|&x| buf.cell(ratatui::layout::Position::new(x, session_y)).unwrap().symbol() == "5")
            .expect("the queue depth digit should render on the session's row");
        let bar_fg = buf.cell(ratatui::layout::Position::new(bar_x, session_y)).unwrap().fg;
        let digit_fg = buf.cell(ratatui::layout::Position::new(digit_x, session_y)).unwrap().fg;
        assert_eq!(bar_fg, p.rust, "bar should stay depth-colored (depth 5 > 3 => RUST)");
        assert_eq!(digit_fg, p.mut_, "digit should use MUT, not ride the bar color");
    }

    #[test]
    fn tag_only_search_query_does_not_dim_matches() {
        // A tag-only query like "#api" leaves no fuzzy remainder, so
        // fuzzy_indices stays empty even though the tag filter already
        // narrowed the rows. Dimming must key on the fuzzy remainder, not on
        // whether a fuzzy match was recorded, or every row renders grey
        // while search is focused.
        let mut sessions = one_session();
        sessions[0].name = "svc-api".into();
        sessions[0].tags = vec!["api".into()];
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false;
        let p = app.theme;
        app.mode = Mode::Search;
        app.search_input.set("#api");
        app.apply_filter_and_sort();
        assert_eq!(app.filtered.len(), 1, "the tag filter should keep the matching session");

        let backend = TestBackend::new(100, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let row_text = |y: u16| -> String {
            (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                .collect()
        };
        let session_y = (0..24u16)
            .find(|&y| row_text(y).contains("svc-api"))
            .expect("the session row should render");
        let name_x = (0..100u16)
            .find(|&x| buf.cell(ratatui::layout::Position::new(x, session_y)).unwrap().symbol() == "s")
            .expect("the session name should render");
        let name_fg = buf.cell(ratatui::layout::Position::new(name_x, session_y)).unwrap().fg;
        assert_ne!(
            name_fg, p.comment,
            "a tag-only query should not dim rows that already passed the tag filter"
        );
    }

    #[test]
    fn objective_hit_is_not_dimmed_while_searching() {
        // A row the filter kept on its objective alone records no highlight
        // indices (they would address the wrong string), so dimming cannot
        // key on fuzzy_indices or the one row that matched renders grey.
        let mut sessions = one_session();
        sessions[0].name = "brave-jang-0f6265".into();
        sessions[0].objective = Some("Rewrite the electron UI shell".into());
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.show_preview = false;
        let p = app.theme;
        app.mode = Mode::Search;
        app.search_input.set("electron");
        app.apply_filter_and_sort();
        assert_eq!(app.filtered.len(), 1, "the objective should keep the session");

        let backend = TestBackend::new(100, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let row_text = |y: u16| -> String {
            (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                .collect()
        };
        let session_y = (0..24u16)
            .find(|&y| row_text(y).contains("brave-jang"))
            .expect("the session row should render");
        let name_x = (0..100u16)
            .find(|&x| buf.cell(ratatui::layout::Position::new(x, session_y)).unwrap().symbol() == "b")
            .expect("the session name should render");
        let name_fg = buf.cell(ratatui::layout::Position::new(name_x, session_y)).unwrap().fg;
        assert_ne!(name_fg, p.comment, "an objective hit is a match and must not render dimmed");
    }

    #[test]
    fn search_bar_hints_tag_syntax_when_input_is_empty() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.mode = Mode::Search;
        let text = render_wide(&mut app);
        assert!(
            text.contains("#tag filters"),
            "empty search input should hint the #tag syntax: {text}"
        );
    }

    #[test]
    fn search_bar_hides_tag_hint_once_typing_starts() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.mode = Mode::Search;
        app.search_input.set("alpha");
        let text = render_wide(&mut app);
        assert!(
            !text.contains("#tag filters"),
            "a real query should not be crowded by the hint: {text}"
        );
    }

    #[test]
    fn table_is_borderless_and_zebra_free() {
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        let backend = TestBackend::new(80, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();
        let mut corners = 0;
        for y in 0..24u16 {
            for x in 0..80u16 {
                let sym = buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol();
                // Table corners are gone; card corners (Task 5) render only when
                // the preview pane is open, which test_app() does not open.
                if sym == "\u{256d}" || sym == "\u{2570}" {
                    corners += 1;
                }
            }
        }
        assert_eq!(corners, 0, "table must render without a bordered Block");

        // "zebra free" is a claim about row backgrounds, not just borders —
        // assert it directly: two adjacent, unselected, non-flashed rows
        // must share the same background instead of alternating.
        let mut sessions = vec![one_session().into_iter().next().unwrap()];
        sessions[0].name = "alpha".into();
        let mut bravo = one_session();
        bravo[0].name = "bravo".into();
        let mut charlie = one_session();
        charlie[0].name = "charlie".into();
        sessions.push(bravo.into_iter().next().unwrap());
        sessions.push(charlie.into_iter().next().unwrap());
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        app.sort_col = SortColumn::Name;
        app.sort_dir = SortDirection::Asc;
        app.apply_filter_and_sort();
        app.table_state.select(Some(0)); // leaves "bravo" and "charlie" unselected
        let backend = TestBackend::new(80, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();
        let row_text = |y: u16| -> String {
            (0..80u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                .collect()
        };
        let bravo_y = (0..24u16)
            .find(|&y| row_text(y).contains("bravo"))
            .expect("bravo row should render");
        let charlie_y = (0..24u16)
            .find(|&y| row_text(y).contains("charlie"))
            .expect("charlie row should render");
        let probe_x = app.table_area.x + SELECT_WIDTH;
        let bravo_bg = buf.cell(ratatui::layout::Position::new(probe_x, bravo_y)).unwrap().bg;
        let charlie_bg = buf.cell(ratatui::layout::Position::new(probe_x, charlie_y)).unwrap().bg;
        assert_eq!(
            bravo_bg, charlie_bg,
            "adjacent unselected rows must share the same background, not alternate"
        );
    }

    #[test]
    fn selected_row_gets_wash_and_locked_row_gets_square() {
        let mut app = App::new(locked_and_recent_sessions());
        app.theme = Palette::dark();
        // Sort by Name so the fixture's two sessions render as plain rows —
        // Created/Modified sort (the default) would inject a time-section
        // divider above row 0 and complicate the gutter-x math below.
        app.sort_col = SortColumn::Name;
        app.sort_dir = SortDirection::Asc;
        app.apply_filter_and_sort();
        // Ensure a deterministic selection on the first row.
        app.table_state.select(Some(0));
        let backend = TestBackend::new(80, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();
        let p = app.theme;
        // Find the selected row by scanning for a cell whose bg == p.wash;
        // the wash must exist somewhere in the table region.
        let mut wash_found = false;
        let mut dot_found = false;
        for y in 0..24u16 {
            for x in 0..80u16 {
                let cell = buf.cell(ratatui::layout::Position::new(x, y)).unwrap();
                if cell.bg == p.wash {
                    wash_found = true;
                }
                if cell.symbol() == "\u{25cf}" || cell.symbol() == "\u{25a0}" {
                    dot_found = true;
                }
            }
        }
        assert!(wash_found, "selected row must carry the wash background");
        assert!(dot_found, "gutter must carry a status dot or locked square");

        // Strengthen: the fixture offers a locked and an unlocked session, so
        // assert the exact gutter glyph on each row at the exact gutter x.
        let rows: Vec<String> = (0..24u16)
            .map(|y| {
                (0..80u16)
                    .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                    .collect::<String>()
            })
            .collect();
        // Exclude the header row: its inline legend also says "recent"/"live".
        let locked_y = rows
            .iter()
            .position(|r| r.contains("locked") && !r.contains("SESSION"))
            .expect("the locked session row should render") as u16;
        let recent_y = rows
            .iter()
            .position(|r| r.contains("recent") && !r.contains("SESSION"))
            .expect("the recent session row should render") as u16;
        let gutter_x = app.table_area.x + SELECT_WIDTH;
        let locked_gutter = buf
            .cell(ratatui::layout::Position::new(gutter_x, locked_y))
            .unwrap()
            .symbol();
        let recent_gutter = buf
            .cell(ratatui::layout::Position::new(gutter_x, recent_y))
            .unwrap()
            .symbol();
        assert_eq!(locked_gutter, "\u{25a0}", "locked row shows the locked square at the gutter x");
        // Live = teal everywhere: the square matches the masthead live count,
        // the preview state line, and the working-task marker. While the
        // animation heartbeat runs it may sit on the lightened blink phase.
        let locked_fg = buf
            .cell(ratatui::layout::Position::new(gutter_x, locked_y))
            .unwrap()
            .fg;
        assert!(
            locked_fg == p.teal || locked_fg == LIGHT_TEAL,
            "the lock square carries a liveness teal phase, got {locked_fg:?}"
        );
        assert_eq!(recent_gutter, "\u{25cf}", "unlocked row shows the recency dot at the gutter x");
    }

    #[test]
    fn lock_square_blinks_between_teal_phases_only_while_animating() {
        let p = Palette::dark();
        // First half of the 2.4s period: base teal.
        assert_eq!(lock_square_color(p, true, 0), p.teal);
        assert_eq!(lock_square_color(p, true, 1100), p.teal);
        // Second half: the lightened phase (dark teal 45,212,191 lifted 45%
        // toward white — known-good literal, not recomputed).
        assert_eq!(lock_square_color(p, true, 1300), LIGHT_TEAL);
        // Idle (heartbeat paused): steady teal in any phase.
        assert_eq!(lock_square_color(p, false, 1300), p.teal);
    }

    #[test]
    fn selected_row_rail_bar_uses_a_rail_stop_color() {
        // The selection accent bar is recolored post-render by sampling the
        // 3-stop rail gradient at a time-driven phase, so the exact color
        // varies frame to frame — but ramp() lands exactly on a stop at each
        // of the 3 phase indices (0/1/2), so the bar's fg must always be a
        // member of the rail set, never an in-between blend or an unrelated
        // color.
        let mut app = App::new(locked_and_recent_sessions());
        app.theme = Palette::dark();
        app.sort_col = SortColumn::Name;
        app.sort_dir = SortDirection::Asc;
        app.apply_filter_and_sort();
        app.table_state.select(Some(0));
        let p = app.theme;
        let backend = TestBackend::new(80, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let bar_fg = (0..24u16)
            .find_map(|y| {
                let cell = buf.cell(ratatui::layout::Position::new(app.table_area.x, y))?;
                (cell.symbol() == SELECT_BAR).then_some(cell.fg)
            })
            .expect("selected row should render the rail accent bar glyph");
        assert!(
            p.rail.contains(&bar_fg),
            "rail bar color {bar_fg:?} should be one of the 3 rail stops {:?}",
            p.rail
        );
    }

    #[test]
    fn secrets_count_uses_ink_not_recency_color() {
        // The Secrets column's digit is a count, not a metadata timestamp —
        // it should read as primary INK, not ride the recency-driven meta
        // color the Created column uses. Age the session so recency_color
        // diverges from ink, or the assertion couldn't tell the two apart.
        use std::time::{Duration, SystemTime};
        let ts = SystemTime::now() - Duration::from_secs(3 * 86400);
        let mut sessions = one_session();
        sessions[0].name = "secrets-probe".into();
        sessions[0].secrets_count = 9;
        sessions[0].modified_ts = Some(ts);
        let mut app = App::new(sessions);
        app.theme = Palette::dark();
        let p = app.theme;
        assert_ne!(
            p.recency_color(Some(ts)),
            p.ink,
            "fixture sanity: recency and ink must differ at this age for the assertion to discriminate"
        );

        let backend = TestBackend::new(100, 24);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();

        let row_text = |y: u16| -> String {
            (0..100u16)
                .map(|x| buf.cell(ratatui::layout::Position::new(x, y)).unwrap().symbol())
                .collect()
        };
        let session_y = (0..24u16)
            .find(|&y| row_text(y).contains("secrets-probe"))
            .expect("the session row should render");
        let secrets_x = (0..100u16)
            .find(|&x| {
                buf.cell(ratatui::layout::Position::new(x, session_y))
                    .unwrap()
                    .symbol()
                    == "9"
            })
            .expect("the secrets count should render on the session's row");
        let cell = buf.cell(ratatui::layout::Position::new(secrets_x, session_y)).unwrap();
        assert_eq!(
            cell.fg, p.ink,
            "secrets count should use INK, not the recency-driven meta color"
        );
    }

    #[test]
    fn card_frame_top_border_carries_title_and_ramp() {
        let p = Palette::light();
        let backend = ratatui::backend::TestBackend::new(40, 8);
        let mut term = ratatui::Terminal::new(backend).unwrap();
        term.draw(|f| {
            let area = ratatui::layout::Rect::new(0, 0, 40, 8);
            card_frame(f.buffer_mut(), area, "preview", p.strong, p);
        })
        .unwrap();
        let buf = term.backend().buffer();
        let cell = |x: u16, y: u16| buf.cell(ratatui::layout::Position::new(x, y)).unwrap();
        assert_eq!(cell(0, 0).symbol(), "\u{256d}");
        assert_eq!(cell(39, 0).symbol(), "\u{256e}");
        assert_eq!(cell(0, 7).symbol(), "\u{2570}");
        assert_eq!(cell(39, 7).symbol(), "\u{256f}");
        // title chars sit in the top border starting at x=1: " preview "
        assert_eq!(cell(2, 0).symbol(), "p");
        // ramp: fg differs across the top row
        assert_ne!(cell(1, 0).fg, cell(38, 0).fg);
    }

    #[test]
    fn preview_pane_shows_labeled_meta() {
        let mut app = preview_test_app();
        let text = render_wide(&mut app);
        for label in ["created", "modified", "state", "repo", "objective"] {
            assert!(text.contains(label), "missing meta label {label}:\n{text}");
        }
    }

    #[test]
    fn an_encrypted_session_shows_its_marker_on_the_row_and_its_vault_in_the_preview() {
        let mut app = preview_test_app();
        app.lock_marker = "enc";
        app.sessions[0].vault = Some(crate::session::Vault::Locked);
        let text = render_wide(&mut app);
        let name = app.sessions[0].name.clone();
        assert!(text.contains(&format!("{name} enc")), "row must carry the marker after the name:\n{text}");
        assert!(
            text.lines().any(|l| l.contains("vault") && l.contains("locked")),
            "preview must name the vault state:\n{text}"
        );

        app.sessions[0].vault = Some(crate::session::Vault::Unlocked);
        let text = render_wide(&mut app);
        assert!(text.lines().any(|l| l.contains("vault") && l.contains("unlocked")), "{text}");
    }

    #[test]
    fn a_session_without_a_vault_shows_neither_marker_nor_vault_row() {
        let mut app = preview_test_app();
        app.lock_marker = "enc";
        let text = render_wide(&mut app);
        assert!(!text.contains(" enc"), "no marker on a plain session:\n{text}");
        assert!(!text.contains("vault"), "no vault row on a plain session:\n{text}");
    }

    #[test]
    fn preview_names_codex_when_it_holds_the_only_seat() {
        let mut app = preview_test_app();
        app.sessions[0].liveness = Liveness::Codex(4242);
        assert!(render_wide(&mut app).contains("live · Codex pid 4242"), "preview identifies Codex");
    }

    #[test]
    fn preview_and_force_prompt_name_both_seats() {
        let pid = std::process::id();
        let root = std::env::temp_dir().join(format!("cs-seat-preview-{pid}"));
        let meta = root.join("busy/.cs");
        std::fs::create_dir_all(meta.join("local")).unwrap();
        std::fs::write(meta.join("session.lock"), pid.to_string()).unwrap();
        std::fs::write(meta.join("local/codex.lock"), pid.to_string()).unwrap();
        let mut app = preview_test_app();
        app.sessions[0].liveness = crate::session::scan_sessions_in(&root)[0].liveness;
        std::fs::remove_dir_all(root).unwrap();
        let preview = render_wide(&mut app);
        app.mode = Mode::ConfirmForceOpen;
        let prompt = render_wide(&mut app);
        assert!(prompt.contains(&format!("Claude pid {pid}, Codex pid {pid}")), "force prompt names both seats");
        assert!(preview.contains(&format!("Claude pid {pid}")) && preview.contains(&format!("Codex pid {pid}")),
            "preview names both seats");
    }

    #[test]
    fn preview_state_row_carries_the_advertised_agent_status() {
        let mut app = preview_test_app();
        app.sessions[0].liveness = Liveness::Locked(4242);
        app.sessions[0].agent_status = Some("waiting".into());
        let text = render_wide(&mut app);
        assert!(
            text.contains("live \u{b7} pid 4242 \u{b7} waiting"),
            "state row must carry the advertised status beside the pid:\n{text}"
        );
    }

    #[test]
    fn preview_state_row_shows_a_served_session_as_remote_with_the_server_pid() {
        let mut app = preview_test_app();
        app.sessions[0].liveness = Liveness::Served { lock: 4242, server: 777 };
        let text = render_wide(&mut app);
        assert!(text.contains("live \u{b7} remote 777"), "state row must name the server:\n{text}");
        assert!(!text.contains("locked"), "a served session is not shown as a plain lock:\n{text}");
    }

    #[test]
    fn preview_state_row_omits_agent_status_when_none_is_advertised() {
        let mut app = preview_test_app();
        app.sessions[0].liveness = Liveness::Locked(4242);
        app.sessions[0].agent_status = None;
        let text = render_wide(&mut app);
        assert!(text.contains("live \u{b7} pid 4242"), "state row missing:\n{text}");
        assert!(
            !text.contains("pid 4242 \u{b7}"),
            "no separator may trail the pid when nothing is advertised:\n{text}"
        );
    }

    #[test]
    fn preview_shows_tags_row_when_tagged() {
        let mut app = preview_test_app_with_tags(vec!["api".into(), "infra".into()]);
        let text = render_wide(&mut app);
        assert!(text.contains("tags"), "tags label missing:\n{text}");
        assert!(text.contains("api, infra"), "joined tag values missing:\n{text}");
    }

    #[test]
    fn preview_omits_tags_row_when_untagged() {
        let mut app = preview_test_app();
        let text = render_wide(&mut app);
        assert!(!text.contains("\ntags"), "tags row must be absent for untagged sessions:\n{text}");
    }

    #[test]
    fn footer_version_never_overwrites_hints_at_80_cols() {
        // At 80 cols the full hint line doesn't fit even without a version —
        // the bug was that the version Paragraph painted over whatever hint
        // text landed at the row's right edge instead of that space being
        // reserved for it. With the fix, the hints Paragraph is clipped to
        // leave a gap (3 cols) plus the version's own width before it's
        // drawn, so the two can never share a cell.
        let _env = VERSION_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        std::env::set_var("CS_VERSION", "9.9.9");
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        let text = render_at(&mut app, 80, 24);
        std::env::remove_var("CS_VERSION");
        let footer_row = text.lines().last().unwrap();
        assert_eq!(footer_row.chars().count(), 80);

        let version_width = 6; // "v9.9.9"
        let gap_start = 80 - version_width - 3; // 71
        let gap_end = 80 - version_width; // 74
        let hints_part = &footer_row[..gap_start];
        let gap_part = &footer_row[gap_start..gap_end];
        let version_part = &footer_row[gap_end..];

        assert!(
            hints_part.contains("q quit"),
            "key hints should still render: {footer_row:?}"
        );
        assert!(
            !hints_part.contains("9.9.9"),
            "version must not bleed into the hints region: {footer_row:?}"
        );
        assert_eq!(
            gap_part, "   ",
            "the reserved gap between hints and version must be blank, not clipped hint text: {footer_row:?}"
        );
        assert_eq!(
            version_part, "v9.9.9",
            "version should be painted whole in its own reserved region: {footer_row:?}"
        );
    }

    #[test]
    fn notes_editing_footer_hints_have_uniform_spacing() {
        // The Notes-focus hint strings use 3-space separators internally,
        // which used to leave a stray leading space on every part after the
        // first once split on 2-space boundaries (e.g. "editing" then
        // " Enter:save", rendering as a 4-space gap). Parts are trimmed
        // before rejoining so every gap is the same 3 spaces.
        let mut app = App::new(one_session());
        app.theme = Palette::dark();
        app.focus = Focus::Notes;
        app.notes_focus = NotesFocus::Editing;
        let text = render_wide(&mut app);
        let footer_row = text.lines().last().unwrap();
        assert!(
            footer_row.contains("editing   Enter save   Esc cancel"),
            "hint parts should be joined by a uniform 3-space gap: {footer_row:?}"
        );
    }

    fn sessions_with_one_archived() -> Vec<Session> {
        let mut v = locked_and_recent_sessions();
        v.push(Session {
            name: "shelved".into(),
            is_adopted: false,
            created: Some("2026-01-01 10:00".into()),
            modified: Some("2026-02-20 14:00".into()),
            modified_ts: Some(std::time::SystemTime::now()),
            liveness: Liveness::Dormant,
            agent_status: None,
            secrets_count: 0,
            queue_depth: 0,
            unread_mail: 0,
            git_repo: None,
            tags: Vec::new(),
            archived: true,
            vault: None,
            objective: None,
        });
        v
    }

    /// Render the given app and return (buffer, rows-as-strings). 115 cols —
    /// wide enough that the Normal-mode footer hint (with its "k label"
    /// expansion and 3-space gaps) doesn't clip, but still short of
    /// PREVIEW_MIN_WIDTH (120) so the layout stays table-only.
    /// Serializes every test that sets, removes, or asserts on the absence of
    /// the process-global CS_VERSION env var. Cargo runs tests on parallel
    /// threads, so an unguarded set_var races every concurrent footer render.
    static VERSION_ENV_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    /// The archive key is a toggle, and the menu has to say which way it will
    /// go — offering "Archive" on an already-archived row would promise the
    /// opposite of what pressing it does.
    #[test]
    fn session_menu_names_the_direction_the_archive_key_will_take() {
        let mut sessions = locked_and_recent_sessions();
        let mut app = App::new(sessions.clone());
        app.mode = Mode::SessionMenu;
        let (_, rows) = render_app(&mut app);
        let menu = rows.join("\n");
        assert!(menu.contains("Archive"), "menu: {}", menu);
        assert!(!menu.contains("Unarchive"), "menu: {}", menu);

        // Both, not one: the default sort decides which row lands under the
        // cursor, and the assertion is about the selected row's state.
        for s in sessions.iter_mut() {
            s.archived = true;
        }
        let mut app = App::new(sessions);
        app.show_archived = true;
        app.apply_filter_and_sort();
        app.mode = Mode::SessionMenu;
        let (_, rows) = render_app(&mut app);
        let menu = rows.join("\n");
        assert!(menu.contains("Unarchive"), "menu: {}", menu);
    }

    /// The whole point of the change: the menu is a floating popup, not a strip
    /// pinned above the footer. Entries stack one per row inside a border, and
    /// the row above the footer still belongs to what is underneath.
    #[test]
    fn session_menu_renders_as_a_popup_not_a_bottom_bar() {
        let mut app = App::new(locked_and_recent_sessions());
        app.mode = Mode::SessionMenu;
        let (_, rows) = render_app(&mut app);
        let open = rows
            .iter()
            .position(|r| r.contains("Open"))
            .expect("the menu must list Open");
        let rename = rows
            .iter()
            .position(|r| r.contains("Rename"))
            .expect("the menu must list Rename");
        assert_ne!(
            open, rename,
            "entries must stack on their own rows, not share one bar row"
        );
        assert!(
            rows[open].contains('\u{2502}'),
            "entries must sit inside a bordered popup: {}",
            rows[open]
        );
        let above_footer = rows.len() - 2;
        assert!(
            !rows[above_footer].contains("Open") && !rows[above_footer].contains("Rename"),
            "the menu must float rather than occupy the row above the footer: {}",
            rows[above_footer]
        );
    }

    /// Derived from MENU_ITEMS rather than a hand-written list: the renderer
    /// used to keep its own second copy of these labels, so an entry added to
    /// one and not the other left a key that worked but was never offered.
    #[test]
    fn session_menu_offers_every_entry_menu_items_declares() {
        let mut app = App::new(locked_and_recent_sessions());
        app.mode = Mode::SessionMenu;
        let (_, rows) = render_app(&mut app);
        let menu = rows.join("\n");
        for (_, label, _) in crate::app::MENU_ITEMS {
            // Archive's label is state-dependent; the test above pins both
            // directions, so it is the one entry excused from a literal match.
            if *label == "Archive" {
                continue;
            }
            assert!(menu.contains(label), "the menu must offer {}: {}", label, menu);
        }
    }

    /// A fixed share of the screen makes a six-line menu read as a mostly-empty
    /// box on a wide terminal, so the popup is sized to its longest entry and
    /// stays that width whatever the terminal does.
    #[test]
    fn session_menu_popup_is_sized_to_its_content_not_the_terminal() {
        let menu_width_at = |cols: u16| -> usize {
            let mut app = App::new(locked_and_recent_sessions());
            app.mode = Mode::SessionMenu;
            // Table-only, so the popup's own border is the only one on the row.
            app.show_preview = false;
            let backend = TestBackend::new(cols, 24);
            let mut terminal = Terminal::new(backend).unwrap();
            terminal.draw(|frame| render(&mut app, frame)).unwrap();
            let buf = terminal.backend().buffer().clone();
            for y in 0..buf.area.height {
                let row: Vec<char> = (0..buf.area.width)
                    .map(|x| {
                        buf.cell(ratatui::layout::Position::new(x, y))
                            .unwrap()
                            .symbol()
                            .chars()
                            .next()
                            .unwrap_or(' ')
                    })
                    .collect();
                if !row.iter().collect::<String>().contains("Rotate narrative") {
                    continue;
                }
                let l = row.iter().position(|c| *c == '\u{2502}').expect("left border");
                let r = row.iter().rposition(|c| *c == '\u{2502}').expect("right border");
                return r - l + 1;
            }
            panic!("the menu must list Rotate narrative");
        };
        let narrow = menu_width_at(100);
        let wide = menu_width_at(200);
        assert_eq!(narrow, wide, "the popup width must not follow the terminal's");
        assert!(wide < 45, "popup is {} cols wide for a ~28-col menu", wide);
    }

    /// Navigation is only visible if the cursor is: the selected row carries
    /// the marker, and its neighbours do not.
    #[test]
    fn session_menu_marks_the_selected_entry() {
        let mut app = App::new(locked_and_recent_sessions());
        app.mode = Mode::SessionMenu;
        app.menu_selected = 2; // Rename
        let (_, rows) = render_app(&mut app);
        let selected = rows
            .iter()
            .find(|r| r.contains("Rename"))
            .expect("the menu must list Rename");
        let other = rows
            .iter()
            .find(|r| r.contains("Delete"))
            .expect("the menu must list Delete");
        assert!(selected.contains(">>"), "selected row: {}", selected);
        assert!(!other.contains(">>"), "unselected row: {}", other);
    }

    /// An entry whose verb has nothing to act on is offered dim: the Secrets
    /// key is gold when the row has secrets and muted when it has none, so the
    /// menu never advertises an empty popup.
    #[test]
    fn session_menu_dims_the_secrets_key_when_the_row_has_none() {
        let p = Palette::dark();
        let key_fg = |sessions: Vec<Session>| -> Color {
            let mut app = App::new(sessions);
            app.theme = p;
            app.mode = Mode::SessionMenu;
            let backend = TestBackend::new(115, 24);
            let mut terminal = Terminal::new(backend).unwrap();
            terminal.draw(|frame| render(&mut app, frame)).unwrap();
            let buf = terminal.backend().buffer().clone();
            for y in 0..buf.area.height {
                let cells: Vec<String> = (0..buf.area.width)
                    .map(|x| {
                        buf.cell(ratatui::layout::Position::new(x, y))
                            .unwrap()
                            .symbol()
                            .to_string()
                    })
                    .collect();
                if !cells.concat().contains("Secrets") {
                    continue;
                }
                // The key cell is the 's' between the brackets on that row.
                let open = cells.iter().position(|c| c == "[").expect("bracketed key");
                return buf
                    .cell(ratatui::layout::Position::new(open as u16 + 1, y))
                    .unwrap()
                    .fg;
            }
            panic!("the menu must list Secrets");
        };

        let none = locked_and_recent_sessions();
        assert_eq!(key_fg(none), p.comment, "no secrets: the key reads unavailable");

        let mut some = locked_and_recent_sessions();
        for s in some.iter_mut() {
            s.secrets_count = 2;
        }
        assert_eq!(key_fg(some), p.gold, "with secrets: the key reads available");
    }

    fn render_app(app: &mut App) -> (ratatui::buffer::Buffer, Vec<String>) {
        let backend = TestBackend::new(115, 24);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let rows = (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect();
        (buf, rows)
    }

    #[test]
    fn masthead_counts_archived_when_present() {
        let mut app = App::new(sessions_with_one_archived());
        app.theme = Palette::light();
        let (_, rows) = render_app(&mut app);
        assert!(rows[0].contains("1 archived"), "masthead row: {}", rows[0]);

        let mut app = App::new(locked_and_recent_sessions());
        app.theme = Palette::light();
        let (_, rows) = render_app(&mut app);
        assert!(!rows[0].contains("archived"), "no archived count when none exist");
    }

    #[test]
    fn archived_row_hidden_until_toggled_then_dimmed() {
        let mut app = App::new(sessions_with_one_archived());
        app.theme = Palette::light();
        let (_, rows) = render_app(&mut app);
        assert!(!rows.iter().any(|r| r.contains("shelved")), "hidden by default");

        app.handle_key(KeyEvent::from(KeyCode::Char('A')));
        let (buf, rows) = render_app(&mut app);
        let y = rows
            .iter()
            .position(|r| r.contains("shelved"))
            .expect("archived row visible after toggle") as u16;
        // The name is not the selected row (selection restores to the previous
        // top session), so its ink must be the dimmed comment tone, not INK.
        let row_cells: Vec<String> = (0..buf.area.width)
            .map(|cx| buf.cell((cx, y)).unwrap().symbol().to_string())
            .collect();
        let x = (0..row_cells.len())
            .find(|&i| row_cells[i..].concat().starts_with("shelved"))
            .expect("shelved cell run") as u16;
        let cell = buf.cell((x, y)).unwrap();
        assert_eq!(cell.fg, Palette::light().comment);
    }

    #[test]
    fn footer_normal_hint_names_archived_toggle() {
        // The hint line barely fits render_app's 115 cols; a version corner
        // (leaked CS_VERSION) would clip "archived", so render without one.
        let _env = VERSION_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        std::env::remove_var("CS_VERSION");
        let mut app = App::new(locked_and_recent_sessions());
        app.theme = Palette::light();
        let (_, rows) = render_app(&mut app);
        let footer = rows.last().unwrap();
        assert!(footer.contains("archived"), "footer: {}", footer);
        assert!(
            footer.contains("a archive"),
            "the key that archives a session must survive the clip too, footer: {}",
            footer
        );
    }

    #[test]
    fn preview_state_reads_archived() {
        let mut app = App::new(sessions_with_one_archived());
        app.theme = Palette::light();
        app.show_archived = true;
        app.apply_filter_and_sort();
        // Select the archived session by finding it in filtered order.
        let pos = app
            .filtered
            .iter()
            .position(|&i| app.sessions[i].name == "shelved")
            .unwrap();
        app.table_state.select(Some(pos));
        let backend = TestBackend::new(160, 30);
        let mut terminal = Terminal::new(backend).unwrap();
        terminal.draw(|frame| render(&mut app, frame)).unwrap();
        let buf = terminal.backend().buffer().clone();
        let rows: Vec<String> = (0..buf.area.height)
            .map(|y| {
                (0..buf.area.width)
                    .filter_map(|x| buf.cell((x, y)).map(|c| c.symbol().to_string()))
                    .collect::<String>()
            })
            .collect();
        assert!(
            rows.iter().any(|r| r.contains("state") && r.contains("archived")),
            "preview should label state archived"
        );
    }

    #[test]
    fn merge_screen_does_not_promise_a_merge_for_a_branch_at_base_head() {
        // merge_worktree_session asks plain `is-ancestor branch HEAD`, which is
        // TRUE at equal tips. _feature_readiness's `merged` adds a strictness
        // guard so the STATE word does not call a fresh worktree merged — so
        // `merged` is the wrong predicate for the plan. `ahead == 0` is exactly
        // the verb's condition.
        let mut app = merge_app();
        app.merge_features[0].merged = false;
        app.merge_features[0].ahead = 0;
        app.merge_features[0].ff = true;
        app.merge_selected = 0;
        let text = render_wide(&mut app);
        assert!(
            !text.contains("fast-forward") && !text.contains("merge commit"),
            "nothing is merged at equal tips, so no merge may be promised:\n{text}"
        );
        assert!(
            text.contains("nothing to land"),
            "the plan must say there is nothing to land:\n{text}"
        );
        assert!(
            !text.contains("temp checkout"),
            "no gate runs when nothing lands:\n{text}"
        );
    }

    #[test]
    fn merge_screen_names_the_temp_gate_and_the_retire_step() {
        // Enter arms /finish: merge in a temp worktree, gate there, fast-forward
        // the base, then retire the worktree. The plan must say where the gate
        // runs and what the retire step removes.
        let mut app = merge_app();
        let text = render_wide(&mut app);
        assert!(text.contains("temp checkout"), "the gate location must be named:\n{text}");
        assert!(text.contains("remove worktree + branch"), "the retire step must say what goes:\n{text}");
        assert!(!text.contains("stay"), "the old retention promise must be gone:\n{text}");
    }

    #[test]
    fn merge_screen_says_retirement_needs_the_conversation_closed() {
        // /finish retires the worktree itself; the plan says what that needs.
        let mut app = merge_app();
        let text = render_wide(&mut app);
        assert!(
            text.contains("needs the myproj@fix-auth conversation closed first"),
            "the retire step must name its precondition:\n{text}"
        );
    }

    #[test]
    fn merge_screen_shows_which_side_holds_a_lock() {
        // base and worktree locks have different remedies, and unlike a dirty
        // tree the ritual cannot resolve either.
        let mut app = merge_app();
        app.merge_features[0].lock = "base".into();
        app.merge_features[0].state = "locked".into();
        app.merge_selected = 0;
        let text = render_wide(&mut app);
        assert!(
            text.contains("base      base session is live"),
            "the detail pane must name the locked side:\n{text}"
        );
        assert!(
            !text.contains("base      clean"),
            "a locked base must not also read clean:\n{text}"
        );
        app.merge_features[0].lock = "worktree".into();
        let text = render_wide(&mut app);
        assert!(
            text.contains("lock      worktree session is live"),
            "the detail pane must name the locked side:\n{text}"
        );
    }

    #[test]
    fn merge_screen_names_a_locked_base_vault() {
        // The retire refuses a locked base vault before anything else in the
        // base, and mounting it is the remedy, so the row and the base line
        // both say so rather than the raw state or "clean".
        let mut app = merge_app();
        app.merge_features[0].state = "vault-locked".into();
        app.merge_selected = 0;
        let text = render_wide(&mut app);
        assert!(text.contains("base vault is locked"), "the row must name the vault:\n{text}");
        assert!(text.contains("base      vault locked"), "the base line must name the vault:\n{text}");
        assert!(!text.contains("base      clean"), "a locked vault must not read clean:\n{text}");
    }

    #[test]
    fn merge_screen_hairline_stays_inside_the_list_card() {
        // The rule is drawn at inner.y + 1. On a short terminal the list shrinks
        // until that row falls past the card and the rule paints across the
        // detail pane's text — Paragraph writes only the cells it has characters
        // for, so the tail survives past the end of a line.
        let mut app = merge_app();
        for h in [8u16, 10, 13, 15, 16, 18, 19] {
            let rows = rows_at(&mut app, 100, h);
            for (y, row) in rows.iter().enumerate() {
                // A rule row is legitimate only when it is nothing but the rule.
                if row.contains('\u{2500}') && row.contains("cs/") {
                    panic!("hairline bled onto detail text at terminal height {h}, row {y}: {row:?}");
                }
            }
        }
    }

    #[test]
    fn merge_screen_names_features_it_cannot_show() {
        // Below a 6-row list no feature row fits. An empty card while features
        // are pending hides data; the title carries the count instead, which
        // costs no rows and so does not compete with the plan.
        let mut app = merge_app();
        let rows = rows_at(&mut app, 100, 19);
        let joined = rows.join("\n");
        assert!(
            joined.contains("hidden"),
            "a list too short for any row must name the count:\n{joined}"
        );
    }

    #[test]
    fn merge_screen_detail_pane_fills_a_tall_terminal() {
        // Both panes were fixed Lengths, so half a tall terminal sat unused.
        // The list stays sized to its features; the detail card takes the slack,
        // because it is the pane that holds prose and cannot scroll.
        let mut app = merge_app();
        app.merge_features.truncate(1);
        let rows = rows_at(&mut app, 120, 48);
        let last_card_edge = rows
            .iter()
            .rposition(|r| r.contains('\u{2570}'))
            .expect("the detail card should render its bottom border");
        assert!(
            last_card_edge >= 40,
            "the detail card should reach the bottom of a 48-row frame, ended at {last_card_edge}"
        );
    }

    #[test]
    fn merge_screen_keeps_the_whole_plan_on_a_short_terminal() {
        // The list scrolls; the detail pane does not. When the terminal is
        // short the list must yield, or the destructive last step vanishes
        // with no indicator.
        let mut app = merge_app();
        let text = render_at(&mut app, 100, 21);
        assert!(
            text.contains("needs the myproj@fix-auth conversation closed first"),
            "the retire line must survive a 21-row terminal:\n{text}"
        );
    }

    #[test]
    fn merge_screen_does_not_promise_a_merge_for_an_already_merged_feature() {
        // merge_worktree_session reads an already-merged branch as "already
        // merged; cleaning up" and skips straight to removal. Promising a merge
        // commit describes work that will never happen.
        let mut app = merge_app();
        app.merge_features[0].merged = true;
        app.merge_features[0].ahead = 0;
        app.merge_selected = 0;
        let text = render_wide(&mut app);
        assert!(
            text.contains("already integrated"),
            "an already-merged feature must say so:\n{text}"
        );
        assert!(
            !text.contains("merge commit") && !text.contains("fast-forward"),
            "nothing is merged, so neither merge shape may be promised:\n{text}"
        );
    }

    #[test]
    fn merge_screen_surfaces_a_dirty_base() {
        // base_dirty stops the merge but appeared nowhere on screen: the row
        // shows only the FIRST blocker, so a dirty base hides behind any other.
        let mut app = merge_app();
        app.merge_features[0].base_dirty = true;
        app.merge_selected = 0;
        let text = render_wide(&mut app);
        assert!(
            text.contains("base") && text.contains("uncommitted"),
            "a dirty base must be visible in the detail pane:\n{text}"
        );
    }

    #[test]
    fn merge_screen_says_one_file_not_one_files() {
        let mut app = merge_app();
        app.merge_features[0].state = "untracked".into();
        app.merge_features[0].untracked = 1;
        let text = render_wide(&mut app);
        assert!(!text.contains("1 files"), "singular count must not say files:\n{text}");
        assert!(text.contains("1 file untracked"), "expected the singular form:\n{text}");
    }

    #[test]
    fn merge_screen_does_not_leave_the_list_card_swallowing_the_screen() {
        // Min(6) gave the list every remaining row, so one feature rendered a
        // near-full-height empty card. The list should size to its content.
        let mut app = merge_app();
        app.merge_features.truncate(1);
        let rows = rows_at(&mut app, 120, 50);
        let list_bottom = rows
            .iter()
            .rposition(|r| r.contains('\u{2570}'))
            .expect("cards should render");
        let detail_top = rows
            .iter()
            .position(|r| r.contains("ON FINISH"))
            .expect("the detail pane should render");
        assert!(
            detail_top < 24,
            "with one feature the detail pane should sit near the top, not below a huge empty card (detail at {detail_top}, last card edge {list_bottom})"
        );
    }

    fn merge_app() -> App {
        let mut app = App::new(one_session());
        app.theme = Palette::light();
        app.mode = Mode::Merge;
        app.merge_base = "myproj".into();
        app.merge_features = vec![
            FeatureRow {
                task: "fix-auth".into(),
                branch: "cs/fix-auth".into(),
                ahead: 7,
                merged: false,
                ff: true,
                wt_dirty: false,
                untracked: 0,
                base_dirty: false,
                lock: "none".into(),
                state: "ready".into(),
            },
            FeatureRow {
                task: "flaky".into(),
                branch: "cs/flaky".into(),
                ahead: 1,
                merged: false,
                ff: false,
                wt_dirty: false,
                untracked: 3,
                base_dirty: false,
                lock: "none".into(),
                state: "untracked".into(),
            },
        ];
        app.merge_selected = 0;
        app
    }

    #[test]
    fn merge_screen_lists_features_with_their_state() {
        let mut app = merge_app();
        let text = render_wide(&mut app);
        assert!(text.contains("FEATURE"), "column header missing:\n{text}");
        assert!(text.contains("fix-auth"), "feature missing:\n{text}");
        assert!(text.contains("ready"), "state missing:\n{text}");
        assert!(text.contains("untracked"), "blocker missing:\n{text}");
        assert!(text.contains("cs/fix-auth"), "branch missing from the detail pane:\n{text}");
    }

    #[test]
    fn merge_screen_says_every_state_as_lib_worktree_does() {
        let lib = concat!(env!("CARGO_MANIFEST_DIR"), "/../lib/30-worktree.sh");
        let records = [
            ("ready", "none", 0, 3, "ready"),
            ("ready", "none", 0, 0, "no commits"),
            ("merged", "none", 0, 0, "merged"),
            ("staged", "worktree", 0, 2, "retire staged"),
            ("untracked", "none", 1, 2, "1 file untracked"),
            ("untracked", "none", 3, 2, "3 files untracked"),
            ("locked", "base", 0, 2, "base session is live"),
            ("locked", "worktree", 0, 2, "worktree session is live"),
            ("dirty", "none", 0, 2, "uncommitted changes"),
            ("base-dirty", "none", 0, 5, "base has uncommitted changes"),
            ("vault-locked", "none", 0, 1, "base vault is locked"),
        ];
        for (state, lock, untracked, ahead, sentence) in records {
            let mut app = merge_app();
            app.merge_features.truncate(1);
            app.merge_features[0].state = state.into();
            app.merge_features[0].lock = lock.into();
            app.merge_features[0].untracked = untracked;
            app.merge_features[0].ahead = ahead;
            let (label, _) = feature_state_cell(&app.merge_features[0], app.theme);
            assert_eq!(label, sentence, "{state}");
            assert!(render_wide(&mut app).contains(sentence), "the row must read {sentence}");

            let shell = std::process::Command::new("bash")
                .args(["-c", r#"source "$1"; shift; _feature_state_sentence "$@""#, "bash", lib, state, lock])
                .args([untracked.to_string(), ahead.to_string()])
                .output()
                .expect("bash runs the shell table");
            assert_eq!(
                String::from_utf8_lossy(&shell.stdout),
                format!("{sentence}\n"),
                "{state}: {}",
                String::from_utf8_lossy(&shell.stderr)
            );
        }
    }

    #[test]
    fn force_open_confirm_says_the_session_is_live() {
        let mut app = App::new(one_session());
        app.sessions[0].liveness = Liveness::Locked(4242);
        app.mode = Mode::ConfirmForceOpen;
        let text = render_wide(&mut app);
        assert!(text.contains("Session 'alpha' is live (PID 4242)."), "the prompt must say live:\n{text}");
    }

    #[test]
    fn merge_screen_promises_a_merge_commit_for_every_ordinary_landing() {
        // The entry merges --no-ff, so the ff/merge-commit split the old
        // verb had is gone: both rows promise a merge commit.
        let mut app = merge_app();
        let text = render_wide(&mut app);
        assert!(text.contains("merge commit"), "an ff-able feature still lands as a merge commit:\n{text}");
        assert!(!text.contains("fast-forward "), "fast-forward is never promised for the landing shape:\n{text}");
        app.merge_selected = 1; // ff: false
        let text = render_wide(&mut app);
        assert!(text.contains("merge commit"), "a non-ff feature lands as a merge commit:\n{text}");
    }

    #[test]
    fn merge_screen_does_not_use_teal() {
        // Teal is reserved exclusively for liveness across the whole product,
        // but the merge screen deliberately keeps the masthead, which
        // legitimately paints teal whenever a session actually is live. The
        // invariant under test is narrower than "no teal on screen": it's
        // that render_merge's own output never does. Scope the scan to the
        // content rect render_merge is passed (chunks[1] in the top-level
        // render) — everything below the masthead's 2 rows and above the
        // footer's 1 row, with no action-bar row in Mode::Merge.
        let mut app = merge_app();
        let p = app.theme;
        let backend = TestBackend::new(120, 30);
        let mut term = Terminal::new(backend).unwrap();
        term.draw(|f| render(&mut app, f)).unwrap();
        let buf = term.backend().buffer();
        for y in 2..29u16 {
            for x in 0..120u16 {
                let cell = buf.cell(ratatui::layout::Position::new(x, y)).unwrap();
                assert_ne!(
                    cell.fg, p.teal,
                    "the merge screen must not use teal (cell {x},{y})"
                );
            }
        }
    }

    #[test]
    fn merge_screen_scrolls_a_list_longer_than_its_viewport() {
        // A base can hold more features than fit. The changelog and legend
        // panes clip rather than scroll; that is not acceptable here, so the
        // list is a Table, the only scrollable widget in the crate.
        let mut app = merge_app();
        app.merge_features = (0..40)
            .map(|i| FeatureRow {
                task: format!("feature-{i:02}"),
                branch: format!("cs/feature-{i:02}"),
                ahead: 1,
                merged: false,
                ff: true,
                wt_dirty: false,
                untracked: 0,
                base_dirty: false,
                lock: "none".into(),
                state: "ready".into(),
            })
            .collect();
        app.merge_selected = 39;
        let text = render_at(&mut app, 120, 30);
        assert!(
            text.contains("feature-39"),
            "the selected row must be scrolled into view:\n{text}"
        );
    }

    #[test]
    fn merge_screen_footer_names_its_keys() {
        let mut app = merge_app();
        let text = render_wide(&mut app);
        // Named keys (Enter, Esc) are capitalized to match every sibling
        // arm's construction; lowercase the footer before comparing rather
        // than asserting a specific case on the rendered text.
        let footer = text.lines().last().unwrap().to_lowercase();
        for hint in ["enter", "r", "esc"] {
            assert!(footer.contains(hint), "footer should hint {hint}: {footer:?}");
        }
    }

    #[test]
    fn merge_screen_shows_a_failed_probe_status() {
        // The `r` re-probe (load_merge_features) sets app.status_message
        // while already in Mode::Merge, unlike the `m` entry point which
        // still runs in Mode::Normal. The footer must paint the status line
        // in both modes, or a failed re-probe empties the list with no
        // visible reason.
        let mut app = merge_app();
        app.set_status("Features failed: boom", StatusLevel::Error);
        let text = render_wide(&mut app);
        assert!(
            text.contains("Features failed: boom"),
            "a probe failure must surface on the merge screen's status line:\n{text}"
        );
    }

    fn git_in(dir: &std::path::Path, args: &[&str]) {
        let out = std::process::Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(["-c", "user.email=t@example.com", "-c", "user.name=t"])
            .args(args)
            .output()
            .expect("git runs");
        assert!(out.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&out.stderr));
    }

    /// A worktree session `proj@task` under `root`, beside its base, whose
    /// repo tracks `src/app.ts` and ignores `node_modules/`.
    fn worktree_session(root: &std::path::Path) -> std::path::PathBuf {
        let base = root.join("proj");
        std::fs::create_dir_all(base.join("src")).unwrap();
        std::fs::write(base.join("src/app.ts"), "export {}").unwrap();
        std::fs::write(base.join(".gitignore"), "node_modules/\n.cs/local/\n").unwrap();
        git_in(&base, &["init", "-q"]);
        git_in(&base, &["add", "src", ".gitignore"]);
        git_in(&base, &["commit", "-qm", "seed"]);
        feature_worktree(root, "task")
    }

    /// Another worktree session `proj@<task>` of the base `worktree_session`
    /// made under `root`.
    fn feature_worktree(root: &std::path::Path, task: &str) -> std::path::PathBuf {
        let wt = root.join(format!("proj@{task}"));
        git_in(&root.join("proj"), &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", &format!("cs/{task}")]);
        std::fs::create_dir_all(wt.join(".cs/local")).unwrap();
        wt
    }

    /// The delete confirm for `proj@task`, rendered: the text of each popup
    /// row from the row holding `first` on, without the popup's borders.
    fn delete_confirm_rows(root: &std::path::Path, width: u16, height: u16, first: &str) -> Vec<String> {
        delete_confirm_rows_of(root, &["proj@task"], width, height, first)
    }

    /// The delete confirm for the sessions `names` (one: `d` on it; more:
    /// each marked, then `D`), rendered: the text of each popup row from the
    /// row holding `first` on, without the popup's borders.
    fn delete_confirm_rows_of(root: &std::path::Path, names: &[&str], width: u16, height: u16, first: &str) -> Vec<String> {
        let _guard = crate::session::test_root::scoped(root.to_path_buf());
        let mut app = App::new(crate::session::scan_sessions());
        if let [name] = names {
            let pos = app.filtered.iter().position(|&i| app.sessions[i].name == *name).unwrap();
            app.table_state.select(Some(pos));
            app.mode = Mode::SessionMenu;
            app.handle_key(KeyEvent::from(KeyCode::Char('d')));
        } else {
            app.marked_sessions.extend(names.iter().map(|n| n.to_string()));
            app.handle_key(KeyEvent::from(KeyCode::Char('D')));
        }
        let rows = rows_at(&mut app, width, height);
        let top = rows.iter().position(|r| r.contains(first)).unwrap_or_else(|| panic!("no row holds {first:?}:\n{}", rows.join("\n")));
        let left = rows[top][..rows[top].find(first).unwrap()].chars().count();
        rows[top..]
            .iter()
            .map(|r| r.chars().skip(left).take_while(|&c| c != '\u{2502}').collect::<String>().trim_end().to_string())
            .collect()
    }

    // The delete confirm lists what git does not track the way `cs -rm` does:
    // the total, then one entry per row, a whole untracked tree as one row
    // with its file count.
    #[test]
    fn delete_confirm_lists_untracked_trees_one_per_row() {
        let root = std::env::temp_dir().join(format!("cs-ui-del-trees-{}", std::process::id()));
        let wt = worktree_session(&root);
        std::fs::create_dir_all(wt.join("node_modules/pkg")).unwrap();
        for i in 0..1200 {
            std::fs::write(wt.join(format!("node_modules/pkg/f{i}")), "").unwrap();
        }
        std::fs::create_dir_all(wt.join("src/__screenshots__")).unwrap();
        std::fs::write(wt.join("src/__screenshots__/a.png"), "").unwrap();
        std::fs::write(wt.join("src/__screenshots__/b.png"), "").unwrap();
        std::fs::write(wt.join("notes.txt"), "draft").unwrap();

        let rows = delete_confirm_rows(&root, 120, 40, "Also deletes");

        assert_eq!(
            rows[..4],
            [
                "Also deletes 1,203 files git does not track:",
                "    node_modules/         (1,200 files)",
                "    src/__screenshots__/  (2 files)",
                "    notes.txt",
            ]
        );
        std::fs::remove_dir_all(&root).ok();
    }

    // A session root's files cs did not create are listed one name per row,
    // as a worktree's untracked files are, and capped the same way, so [D]
    // says which files it deletes. The popup takes the rows its lines use:
    // at 80x24 the rows left hold thirteen names and the count of the rest,
    // and the popup's border follows the key hint.
    #[test]
    fn delete_confirm_lists_files_cs_did_not_create_one_per_row() {
        let root = std::env::temp_dir().join(format!("cs-ui-del-root-files-{}", std::process::id()));
        std::fs::create_dir_all(root.join("rel/.cs/local")).unwrap();
        for i in 0..15 {
            std::fs::write(root.join(format!("rel/quarterly-report-draft-{i:02}.md")), "x").unwrap();
        }

        let rows = delete_confirm_rows_of(&root, &["rel"], 80, 24, "Also deletes");

        let mut expected = vec!["Also deletes files cs did not create:".to_string()];
        expected.extend((0..13).map(|i| format!("    quarterly-report-draft-{i:02}.md")));
        expected.extend(["    ... and 2 more", "", "[D] Delete those files too: no", ""].map(String::from));
        assert_eq!(rows.iter().take(expected.len()).collect::<Vec<_>>(), expected.iter().collect::<Vec<_>>());
        assert!(rows[expected.len()].starts_with("[y] Confirm"), "the key hint stays on screen: {rows:?}");
        assert!(rows[expected.len() + 1].starts_with('\u{2500}'), "the popup's border follows the key hint: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // On a terminal too short for twenty entries the confirm lists fewer, so
    // the grant and the key hint under the list stay on screen.
    #[test]
    fn delete_confirm_lists_fewer_entries_on_a_short_terminal() {
        let root = std::env::temp_dir().join(format!("cs-ui-del-short-{}", std::process::id()));
        let wt = worktree_session(&root);
        for i in 1..=25 {
            std::fs::write(wt.join(format!("n{i:02}.txt")), "").unwrap();
        }

        let rows = delete_confirm_rows(&root, 120, 20, "Also deletes");

        assert_eq!(
            rows[..11],
            [
                "Also deletes 25 files git does not track:",
                "    n01.txt",
                "    n02.txt",
                "    n03.txt",
                "    n04.txt",
                "    n05.txt",
                "    n06.txt",
                "    n07.txt",
                "    n08.txt",
                "    n09.txt",
                "    ... and 16 more",
            ]
        );
        assert!(rows.iter().any(|r| r == "[D] Delete those files too: no"), "the grant stays on screen: {rows:?}");
        assert!(rows.iter().any(|r| r.starts_with("[y] Confirm")), "the key hint stays on screen: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // An entry takes one row whatever its length: a path wider than the
    // popup is shortened in the middle, so the grant and the key hint under
    // the list stay on screen. At 120 columns the popup holds 58, which
    // leaves a directory 43 beside "(3 files)".
    #[test]
    fn delete_confirm_shortens_a_long_path_to_one_row() {
        let root = std::env::temp_dir().join(format!("cs-ui-del-long-{}", std::process::id()));
        let wt = worktree_session(&root);
        let components =
            ["accordion", "breadcrumb", "date-picker", "dropdown-menu", "navigation-menu", "pagination", "tooltip"];
        for name in components {
            let dir = wt.join("src/lib/components").join(name);
            std::fs::create_dir_all(dir.join("__screenshots__")).unwrap();
            std::fs::write(dir.join("index.ts"), "export {}").unwrap();
        }
        git_in(&wt, &["add", "src/lib"]);
        git_in(&wt, &["commit", "-qm", "components"]);
        for name in components {
            for shot in ["a.png", "b.png", "c.png"] {
                std::fs::write(wt.join("src/lib/components").join(name).join("__screenshots__").join(shot), "").unwrap();
            }
        }

        let rows = delete_confirm_rows(&root, 120, 40, "Also deletes");

        assert_eq!(
            rows[..10],
            [
                "Also deletes 21 files git does not track:",
                "    src/lib/components/ac…dion/__screenshots__/  (3 files)",
                "    src/lib/components/br…rumb/__screenshots__/  (3 files)",
                "    src/lib/components/da…cker/__screenshots__/  (3 files)",
                "    src/lib/components/dr…menu/__screenshots__/  (3 files)",
                "    src/lib/components/na…menu/__screenshots__/  (3 files)",
                "    src/lib/components/pa…tion/__screenshots__/  (3 files)",
                "    src/lib/components/tooltip/__screenshots__/  (3 files)",
                "",
                "[D] Delete those files too: no",
            ]
        );
        assert!(rows[11].starts_with("[y] Confirm"), "the key hint stays on screen: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // A path is measured in the columns it takes on screen, where a wide
    // character takes two: a file gets the popup's 58 columns less the
    // indent, a directory what "(1 file)" leaves of them.
    #[test]
    fn delete_confirm_shortens_by_the_columns_a_path_takes() {
        use unicode_width::UnicodeWidthChar;
        let root = std::env::temp_dir().join(format!("cs-ui-del-wide-{}", std::process::id()));
        let wt = worktree_session(&root);
        let wide = "一二三四五六七八九十一二三四五六七八九十";
        std::fs::create_dir_all(wt.join("src").join(wide)).unwrap();
        std::fs::write(wt.join("src").join(wide).join("a.png"), "").unwrap();
        std::fs::write(
            wt.join("src/a-component-with-a-very-long-descriptive-name-that-keeps-going.stories.ts"),
            "",
        )
        .unwrap();
        // The screen holds a wide character in one cell and a blank in the next.
        let on_screen = |text: &str| -> String {
            text.chars().flat_map(|c| if c.width() == Some(2) { vec![c, ' '] } else { vec![c] }).collect()
        };

        let rows = delete_confirm_rows(&root, 120, 40, "Also deletes");

        assert_eq!(
            rows[..5],
            [
                "Also deletes 2 files git does not track:".to_string(),
                "    src/a-component-with-a-very…hat-keeps-going.stories.ts".to_string(),
                on_screen("    src/一二三四五六七八九…一二三四五六七八九十/  (1 file)"),
                String::new(),
                "[D] Delete those files too: no".to_string(),
            ]
        );
        assert!(rows[6].starts_with("[y] Confirm"), "the key hint stays on screen: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    /// A 40-character worktree session name under the `worktree_session` base.
    const LONG_TASK: &str = "abcdefghijklmnopqrstuvwxyz012345678";

    // Every line of the delete confirm takes one row, the question naming
    // the session and the listing's header included: one wider than the
    // popup is shortened in the middle, so the grant and the key hint stay
    // on screen for a long session name. At 80 columns the popup holds 38,
    // at 120 it holds 58.
    #[test]
    fn delete_confirm_gives_each_line_one_row_for_a_long_session_name() {
        let root = std::env::temp_dir().join(format!("cs-ui-del-name-{}", std::process::id()));
        worktree_session(&root);
        let wt = feature_worktree(&root, LONG_TASK);
        let name = format!("proj@{LONG_TASK}");
        assert_eq!(name.chars().count(), 40, "fixture: a 40-character session name");
        for file in ["a.txt", "b.txt", "c.txt"] {
            std::fs::write(wt.join(file), "").unwrap();
        }

        let rows = delete_confirm_rows_of(&root, &[&name], 80, 24, "Delete session");
        assert_eq!(
            rows[..10],
            [
                "Delete session 'pro…tuvwxyz012345678'?",
                "This cannot be undone.",
                "",
                "Also deletes 3 file…it does not track:",
                "    a.txt",
                "    b.txt",
                "    c.txt",
                "",
                "[D] Delete those files too: no",
                "",
            ]
        );
        assert!(rows[10].starts_with("[y] Confirm"), "the key hint stays on screen at 80x24: {rows:?}");
        assert!(rows[11].starts_with('\u{2500}'), "the popup's border follows the key hint: {rows:?}");

        let rows = delete_confirm_rows_of(&root, &[&name], 120, 40, "Delete session");
        assert_eq!(
            rows[..10],
            [
                "Delete session 'proj@abcdefghijklmnopqrstuvwxyz012345678'?",
                "This cannot be undone.",
                "",
                "Also deletes 3 files git does not track:",
                "    a.txt",
                "    b.txt",
                "    c.txt",
                "",
                "[D] Delete those files too: no",
                "",
            ]
        );
        assert!(rows[10].starts_with("[y] Confirm"), "the key hint stays on screen at 120x40: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // The single delete confirm draws from the session it carries, so it
    // still shows that session when no row of the table is selected.
    #[test]
    fn delete_confirm_draws_its_session_with_no_row_selected() {
        let mut app = App::new(one_session());
        app.mode = Mode::ConfirmDelete(DeleteConfirm {
            targets: DeleteTargets::One("alpha".into()),
            countdown_start: std::time::Instant::now() - std::time::Duration::from_secs(60),
            warnings: Vec::new(),
            offers: crate::session::RemoveGrants::default(),
            grants: crate::session::RemoveGrants::default(),
        });
        app.table_state.select(None);

        let screen = rows_at(&mut app, 100, 24).join("\n");

        assert!(screen.contains("Delete session 'alpha'?"), "the question names the session:\n{screen}");
        assert!(screen.contains("This cannot be undone."), "the note is drawn:\n{screen}");
        assert!(screen.contains("[y] Confirm  [n/Esc] Cancel"), "the key hint is drawn:\n{screen}");
    }

    // The batch delete confirm gives each line one row too: the list of
    // names and a warning naming its session are shortened in the middle.
    // At 80 columns the popup holds 42, at 120 it holds 64.
    #[test]
    fn batch_delete_confirm_gives_each_line_one_row_for_long_session_names() {
        let root = std::env::temp_dir().join(format!("cs-ui-batch-name-{}", std::process::id()));
        worktree_session(&root);
        let wt = feature_worktree(&root, LONG_TASK);
        feature_worktree(&root, "bbcdefghijklmnopqrstuvwxyz012345678");
        for file in ["a.txt", "b.txt", "c.txt"] {
            std::fs::write(wt.join(file), "").unwrap();
        }
        let names = [format!("proj@{LONG_TASK}"), "proj@bbcdefghijklmnopqrstuvwxyz012345678".to_string()];
        let names: Vec<&str> = names.iter().map(String::as_str).collect();

        let rows = delete_confirm_rows_of(&root, &names, 80, 24, "Delete 2 sessions?");
        assert_eq!(
            rows[..11],
            [
                "Delete 2 sessions?",
                "proj@abcdefghijklmnop…pqrstuvwxyz012345678",
                "",
                "proj@abcdefghijklmnop… git does not track:",
                "    a.txt",
                "    b.txt",
                "    c.txt",
                "",
                "[D] Delete those files too: no",
                "",
                "This cannot be undone.",
            ]
        );
        assert!(rows[11].starts_with("[y] Confirm"), "the key hint stays on screen at 80x24: {rows:?}");

        let rows = delete_confirm_rows_of(&root, &names, 120, 40, "Delete 2 sessions?");
        assert_eq!(
            rows[..11],
            [
                "Delete 2 sessions?",
                "proj@abcdefghijklmnopqrstuvwxyz0…efghijklmnopqrstuvwxyz012345678",
                "",
                "proj@abcdefghijklmnopqrstuvwxyz0…tes 3 files git does not track:",
                "    a.txt",
                "    b.txt",
                "    c.txt",
                "",
                "[D] Delete those files too: no",
                "",
                "This cannot be undone.",
            ]
        );
        assert!(rows[11].starts_with("[y] Confirm"), "the key hint stays on screen at 120x40: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    /// Worktree sessions `proj@t01`..`proj@t<count>` of the `worktree_session`
    /// base under `root`, each holding one file git does not track, `a.txt`.
    fn warned_worktrees(root: &std::path::Path, count: usize) -> Vec<String> {
        worktree_session(root);
        (1..=count)
            .map(|i| {
                let task = format!("t{i:02}");
                std::fs::write(feature_worktree(root, &task).join("a.txt"), "").unwrap();
                format!("proj@{task}")
            })
            .collect()
    }

    // However many marked sessions carry a warning, the batch confirm keeps
    // its grant and its key hint on screen: the warnings share the rows the
    // screen has left, and those past them are counted on one row.
    #[test]
    fn batch_delete_confirm_keeps_its_keys_on_screen_for_any_number_of_warned_sessions() {
        let root = std::env::temp_dir().join(format!("cs-ui-batch-many-{}", std::process::id()));
        let names = warned_worktrees(&root, 18);
        // At 80x24, 8 warned sessions overrun the rows left and 16 overrun
        // them with headers alone; at 120x40, 17 overrun them.
        for (width, height, n) in [(80, 24, 7), (80, 24, 8), (80, 24, 10), (80, 24, 16), (120, 40, 17), (120, 40, 18)] {
            let marked: Vec<&str> = names[..n].iter().map(String::as_str).collect();
            let rows = delete_confirm_rows_of(&root, &marked, width, height, &format!("Delete {n} sessions?"));
            let hint = rows
                .iter()
                .position(|r| r.starts_with("[y] Confirm"))
                .unwrap_or_else(|| panic!("{n} warned at {width}x{height}: no key hint on screen:\n{}", rows.join("\n")));
            assert_eq!(
                rows[hint - 4..hint],
                ["", "[D] Delete those files too: no", "", "This cannot be undone."],
                "{n} warned at {width}x{height}: the grant stays on screen above the hint:\n{}",
                rows.join("\n")
            );
        }
        std::fs::remove_dir_all(&root).ok();
    }

    // The warnings fill the rows the screen has left in order: each gets its
    // header row, the first ones their entries until the rows run out, and
    // when even the headers do not fit, the last row counts the rest. At
    // 120x40 the batch confirm with the [D] grant leaves 30 rows for them.
    #[test]
    fn batch_delete_confirm_fills_the_rows_left_with_warnings_in_order() {
        let root = std::env::temp_dir().join(format!("cs-ui-batch-fill-{}", std::process::id()));
        let names = warned_worktrees(&root, 32);
        let header = |name: &str| format!("{name}: Also deletes 1 file git does not track:");

        let marked: Vec<&str> = names[..17].iter().map(String::as_str).collect();
        let rows = delete_confirm_rows_of(&root, &marked, 120, 40, "Delete 17 sessions?");
        let mut expected = vec![String::new()];
        for (i, name) in marked.iter().enumerate() {
            expected.push(header(name));
            if i < 13 {
                expected.push("    a.txt".to_string());
            }
        }
        expected.extend(["", "[D] Delete those files too: no", "", "This cannot be undone."].map(String::from));
        assert_eq!(rows[2..2 + expected.len()], expected[..], "17 warned:\n{}", rows.join("\n"));
        assert!(rows[2 + expected.len()].starts_with("[y] Confirm"), "17 warned: {rows:?}");

        let marked: Vec<&str> = names.iter().map(String::as_str).collect();
        let rows = delete_confirm_rows_of(&root, &marked, 120, 40, "Delete 32 sessions?");
        let mut expected = vec![String::new()];
        expected.extend(marked[..29].iter().map(|name| header(name)));
        expected.extend(["... and 3 more warnings", "", "[D] Delete those files too: no", "", "This cannot be undone."].map(String::from));
        assert_eq!(rows[2..2 + expected.len()], expected[..], "32 warned:\n{}", rows.join("\n"));
        assert!(rows[2 + expected.len()].starts_with("[y] Confirm"), "32 warned: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // When the screen leaves the warnings one row, the confirm spends it on
    // the count rather than on the blank row above it, so warnings that exist
    // are never hidden while [D] and [y] show. At 80x10 the batch confirm with
    // the [D] grant leaves exactly one.
    #[test]
    fn batch_delete_confirm_counts_its_warnings_in_the_one_row_left() {
        let root = std::env::temp_dir().join(format!("cs-ui-batch-one-row-{}", std::process::id()));
        let names = warned_worktrees(&root, 2);
        let marked: Vec<&str> = names.iter().map(String::as_str).collect();

        let rows = delete_confirm_rows_of(&root, &marked, 80, 10, "Delete 2 sessions?");

        assert_eq!(
            rows[..7],
            [
                "Delete 2 sessions?",
                "proj@t01, proj@t02",
                "... and 2 more warnings",
                "",
                "[D] Delete those files too: no",
                "",
                "This cannot be undone.",
            ],
            "{}",
            rows.join("\n")
        );
        assert!(rows[7].starts_with("[y] Confirm"), "the key hint stays on screen: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    // When the screen leaves the warnings no row at all, the confirm gives
    // them the blank row above its grant, so the count sits directly over
    // [D] Delete those files too. At 80x9 the batch confirm's other lines
    // fill the screen, as the single confirm's do at 80x8.
    #[test]
    fn delete_confirms_count_their_warnings_over_the_grant_when_no_row_is_left() {
        let root = std::env::temp_dir().join(format!("cs-ui-batch-no-row-{}", std::process::id()));
        let names = warned_worktrees(&root, 2);
        let marked: Vec<&str> = names.iter().map(String::as_str).collect();

        let rows = delete_confirm_rows_of(&root, &marked, 80, 9, "Delete 2 sessions?");
        assert_eq!(
            rows[..6],
            [
                "Delete 2 sessions?",
                "proj@t01, proj@t02",
                "... and 2 more warnings",
                "[D] Delete those files too: no",
                "",
                "This cannot be undone.",
            ],
            "batch at 80x9:\n{}",
            rows.join("\n")
        );
        assert!(rows[6].starts_with("[y] Confirm"), "the key hint stays on screen at 80x9: {rows:?}");

        let rows = delete_confirm_rows_of(&root, &["proj@t01"], 80, 8, "Delete session");
        assert_eq!(
            rows[..5],
            [
                "Delete session 'proj@t01'?",
                "This cannot be undone.",
                "Also deletes 1 file…it does not track:",
                "[D] Delete those files too: no",
                "",
            ],
            "single at 80x8:\n{}",
            rows.join("\n")
        );
        assert!(rows[5].starts_with("[y] Confirm"), "the key hint stays on screen at 80x8: {rows:?}");
        std::fs::remove_dir_all(&root).ok();
    }
}
