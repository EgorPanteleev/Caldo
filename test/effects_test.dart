import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter, TileMode;

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/l10n/words_en.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effect_composition.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/theme/pipeline.dart';
import 'package:caldo/widgets/chat_reply_indicator.dart';
import 'package:flutter/material.dart'
    show Brightness, Color, ColorFilter, Colors, Rect, ThemeMode;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a way back goes back to the preset, keeping the pipelines made', () {
    const blue = Color(0xFF3366CC);
    const red = Color(0xFFCC3333);
    final run = [
      Effect(EffectKind.blur, const {'radius': 12.0}),
    ];
    final preset = Look.defaults
        .withColour(Surface.panel, Brightness.dark, blue)
        .withEffects(Surface.cards, run)
        .withSignal(Signal.values.first, red)
        .copyWith(corners: 22)
        .withPipeline(Pipeline(id: 1, name: 'Frost', effects: run));
    // The existing pipeline was renamed and a new one was added.
    final changed = preset
        .withColour(Surface.panel, Brightness.dark, red)
        .withColour(Surface.head, Brightness.dark, red)
        .withEffects(Surface.cards, const [])
        .withSignal(Signal.values.first, null)
        .copyWith(corners: 8)
        .withPipeline(preset.pipelineById(1)!.copyWith(name: 'Haze'))
        .withPipeline(Pipeline(id: 2, name: 'Mist', effects: run));

    final back = changed.resetTo(preset);
    expect(back.colourOf(Surface.panel, Brightness.dark), blue);
    expect(back.colourOf(Surface.head, Brightness.dark), isNull);
    expect(back.effectsOf(Surface.cards), run);
    expect(back.signalOf(Signal.values.first), red);
    expect(back.corners, 22);
    expect(back.pipelines.map((p) => (p.id, p.name)), [
      (1, 'Frost'),
      (2, 'Mist'),
    ]);
    // The preset's pipeline as it has it, edits since undone.
    expect(back.pipelines.first.effects, run);
    expect(back.resetTo(preset), back);

    // One part at a time.
    expect(changed.colourAs(preset, Surface.panel, Brightness.dark), isFalse);
    final colour = changed.withColourOf(preset, Surface.panel, Brightness.dark);
    expect(colour.colourOf(Surface.panel, Brightness.dark), blue);
    expect(colour.colourAs(preset, Surface.panel, Brightness.dark), isTrue);
    expect(colour.colourOf(Surface.head, Brightness.dark), red);

    expect(changed.effectsAs(preset, Surface.cards), isFalse);
    final effects = changed.withEffectsOf(preset, Surface.cards);
    expect(effects.effectsOf(Surface.cards), run);
    expect(effects.effectsAs(preset, Surface.cards), isTrue);
    // Set to none, back as built when the preset has them as built.
    final none = Look.defaults.withEffects(Surface.head, const []);
    expect(none.effectsAs(Look.defaults, Surface.head), isFalse);
    expect(
      none.withEffectsOf(Look.defaults, Surface.head).effectsSet(Surface.head),
      isFalse,
    );

    expect(changed.signalsAs(preset), isFalse);
    expect(changed.withSignalsOf(preset).signalOf(Signal.values.first), red);
    expect(changed.withSignalsOf(preset).signalsAs(preset), isTrue);
  });

  test(
    'pipeline restores use preset identity and preserve unrelated edits',
    () {
      final frost = Pipeline(
        id: 1,
        name: 'Frost',
        effects: [
          Effect(EffectKind.blur, {'radius': 24.0}),
        ],
      );
      final panels = Pipeline(id: 2, name: 'Panels');
      final saved = Look.defaults
          .withPipeline(frost)
          .withPipeline(panels)
          .using(Surface.head, frost)
          .using(Surface.panel, panels);
      final renamed = frost
          .withBase(Brightness.dark, const Color(0xFF112233))
          .withBase(Brightness.light, const Color(0xFF445566))
          .copyWith(name: 'Renamed', opacity: () => .35, effects: []);
      final changedFrost = Pipeline.fromJson(renamed.toJson())!;
      final changed = saved
          .withoutPipeline(panels)
          .withPipeline(changedFrost)
          .using(Surface.head, null)
          .using(Surface.panel, changedFrost)
          .using(Surface.bar, changedFrost)
          .copyWith(corners: 10);

      final colour = changed.withColourOf(saved, Surface.bar, Brightness.dark);
      final pipeline = colour.pipelineOf(Surface.bar)!;
      expect(pipeline.baseOf(Brightness.dark), isNull);
      expect(pipeline.opacity, isNull);
      expect(
        pipeline.baseOf(Brightness.light),
        changedFrost.baseOf(Brightness.light),
      );
      expect(pipeline.effects, isEmpty);
      expect(
        changed.withEffectsOf(saved, Surface.bar).effectsOf(Surface.bar),
        frost.effects,
      );

      final assignment = changed.withAssignmentOf(saved, Surface.head);
      expect(assignment.pipelineOf(Surface.head), changedFrost);
      final whole = changed.withPipelineOf(saved, frost.id);
      expect(whole, saved.copyWith(corners: 10));
      expect(whole.pipelineOf(Surface.panel), panels);
      expect(whole.withPipelineOf(saved, frost.id), whole);
      expect(changed.nextPipelineId(base: saved), 3);
      expect(changed.withPipelineOf(Look.defaults, frost.id), changed);
    },
  );

  test(
    'legacy pipeline collisions retain both pipelines and live assignments',
    () {
      final saved = Look.fromStorage(
        '{"v":10,"pipelines":[{"id":1,"name":"Frost","effects":[]},'
        '{"id":2,"name":"Panels","effects":[]}],"uses":{"head":1,"panel":2}}',
      );
      final live = Look.fromStorage(
        '{"v":10,"pipelines":[{"id":1,"name":"Haze","opacity":0.4,"effects":[]},'
        '{"id":2,"name":"Panels","effects":[]}],"uses":{"head":1,"bar":1,"panel":2}}',
      );
      final haze = live.pipelineById(1)!;
      final frost = saved.pipelineById(1)!;
      final panels = saved.pipelineById(2)!;

      expect(live.assignmentAs(saved, Surface.head), isFalse);
      expect(live.withPipelineOf(saved, 1), live);
      expect(live.withColourOf(saved, Surface.head, Brightness.dark), live);
      expect(live.withEffectsOf(saved, Surface.head), live);

      final reassigned = live.withAssignmentOf(saved, Surface.head);
      final movedHaze = haze.copyWith(id: 3);
      expect(reassigned.pipelineOf(Surface.head), frost);
      expect(reassigned.pipelineOf(Surface.bar), movedHaze);
      expect(reassigned.pipelineOf(Surface.panel), panels);
      expect(reassigned.withAssignmentOf(saved, Surface.head), reassigned);
      expect(Look.fromStorage(reassigned.toStorage()), reassigned);

      final reset = live.resetTo(saved);
      expect(reset.pipelines, [frost, panels, movedHaze]);
      expect(reset.pipelineOf(Surface.head), frost);
      expect(reset.pipelineOf(Surface.bar), isNull);
      expect(reset.resetTo(saved), reset);

      // A whole-pipeline restore can also need an assignment to a deleted
      // pipeline. Bring it back without taking Haze off its other users.
      final withPanelsOnHead = live.using(Surface.head, panels);
      final restoredPanels = withPanelsOnHead.withPipelineOf(saved, panels.id);
      expect(restoredPanels, reassigned);
    },
  );

  test('a new pipeline identity distinguishes even a matching legacy name', () {
    final saved = Pipeline(id: 1, name: 'Frost');
    final created = Pipeline.create(id: 1, name: 'Frost');
    expect(created.matchesPreset(saved), isFalse);
    final reloaded = Pipeline.fromJson(
      created.copyWith(name: 'Haze').toJson(),
    )!;
    expect(reloaded.matchesPreset(created), isTrue);
    expect(
      created.copyAs(id: 1, name: 'Frost').matchesPreset(created),
      isFalse,
    );
  });

  test('Dark is solid and its previous Frost pipeline remains available', () {
    final originals = LookPreset.builtIn.take(2);
    expect(originals.map((p) => (p.name, p.themeMode, p.accent.id)), [
      ('Dark', ThemeMode.dark, 'violet'),
      ('Light', ThemeMode.light, 'violet'),
    ]);
    for (final surface in Surface.withEffects) {
      expect(
        originals.first.look.effectsOf(surface),
        isEmpty,
        reason: '$surface',
      );
    }
    expect(LookPreset.builtIn, contains(LookPreset.darkFrost));
    for (final preset in [LookPreset.darkFrost, originals.last]) {
      final brightness = preset.themeMode == ThemeMode.light
          ? Brightness.light
          : Brightness.dark;
      for (final surface in LookPreset.floating) {
        expect(preset.look.glassOf(surface), isTrue, reason: '$surface');
        // Let through, or the blur under it would not be seen.
        final colour = preset.look.colourOf(surface, brightness)!;
        expect(colour.a, inInclusiveRange(0.5, 0.9), reason: '$surface');
      }
      expect(preset.look.glassOf(Surface.field), isFalse);
      expect(preset.look.glassOf(Surface.cards), isFalse);
    }
  });

  test('Midnight Glass ships the supplied preset under its own name', () {
    final supplied = LookPreset.fromText(
      File('test/fixtures/midnight_glass.json').readAsStringSync(),
    ).single;
    final midnight = LookPreset.builtIn.singleWhere(
      (preset) => preset.name == 'Midnight Glass',
    );
    expect(
      supplied.matches(
        midnight.themeMode,
        midnight.accent,
        midnight.look
            .withColour(Surface.replyCircle, Brightness.dark, null)
            .copyWith(showTabBarOutline: true),
      ),
      isTrue,
    );
  });

  test('each built-in has a distinct reply circle with a readable arrow', () {
    final circles = <Color>{};
    for (final preset in LookPreset.builtIn) {
      final brightness = preset.themeMode == ThemeMode.light
          ? Brightness.light
          : Brightness.dark;
      final look = preset.look;
      final circle = look.colourOf(Surface.replyCircle, brightness)!;
      expect(circles.add(circle), isTrue, reason: preset.name);
      expect(circle, isNot(preset.accent.color), reason: preset.name);
      expect(look.colourOf(Surface.replyIcon, brightness), isNull);
      final ink = ChatReplyIndicator.defaultInk(circle);
      final luminance = [circle.computeLuminance(), ink.computeLuminance()]
        ..sort();
      expect(
        (luminance.last + .05) / (luminance.first + .05),
        greaterThanOrEqualTo(4.5),
        reason: preset.name,
      );
    }
  });

  test(
    'built-in presets have distinct looks and round-trip as saved copies',
    () {
      final presets = LookPreset.builtIn;
      final back = LookPreset.fromStorage(LookPreset.toStorage(presets));
      expect(presets.map((preset) => preset.name), isNot(contains('Indigo')));
      expect(
        presets.map((preset) => preset.name).toSet(),
        hasLength(presets.length),
      );
      expect(
        presets.map((p) => (p.themeMode, p.accent.id, p.look)).toSet(),
        hasLength(presets.length),
      );
      for (final (index, preset) in presets.indexed) {
        expect(preset.isBuiltIn, isTrue);
        expect(preset.look.showTabBarOutline, isFalse, reason: preset.name);
        expect(back[index].name, preset.name);
        expect(
          back[index].matches(preset.themeMode, preset.accent, preset.look),
          isTrue,
          reason: preset.name,
        );
        expect(back[index].isBuiltIn, isFalse);
      }

      final midnight = presets
          .singleWhere((p) => p.name == 'Midnight Glass')
          .look;
      final daylight = presets.singleWhere((p) => p.name == 'Daylight Glass');
      expect(daylight.themeMode, ThemeMode.light);
      for (final surface in Surface.values) {
        expect(
          daylight.look.pipelineOf(surface)?.id,
          midnight.pipelineOf(surface)?.id,
          reason: surface.name,
        );
      }
      expect(
        daylight.look
            .colourOf(Surface.ground, Brightness.light)!
            .computeLuminance(),
        greaterThan(0.75),
      );
      expect(
        EffectComposition.liquidGlass(
          daylight.look.effectsOf(Surface.chatIslands),
        ),
        isTrue,
      );

      final forest = presets.singleWhere((p) => p.name == 'Forest');
      expect(forest.accent.id, 'green');
      expect(forest.look.glassOf(Surface.bar), isTrue);
      final cocoa = presets.singleWhere((p) => p.name == 'Cocoa');
      expect(cocoa.accent.id, 'amber');
      expect(cocoa.look.glassOf(Surface.bar), isFalse);
      expect(cocoa.look.effectsOf(Surface.panel).single.kind, EffectKind.noise);
      final graphite = presets.singleWhere((p) => p.name == 'Graphite').look;
      expect(graphite.effectsOf(Surface.ground), isEmpty);
      expect(graphite.fillSelectedTabIcons, isFalse);
    },
  );

  test('presets keep theme, accent and look, and skip what is unreadable', () {
    final look = Look.defaults
        .withColour(Surface.panel, Brightness.light, const Color(0xFF336699))
        .copyWith(corners: 20);
    final kept = LookPreset.toStorage([
      LookPreset(
        name: 'Day',
        themeMode: ThemeMode.light,
        accent: AppAccent.byId('amber'),
        look: look,
      ),
    ]);
    final back = LookPreset.fromStorage(kept).single;
    expect(back.name, 'Day');
    expect(
      back.matches(ThemeMode.light, AppAccent.byId('amber'), look),
      isTrue,
    );
    expect(
      back.matches(ThemeMode.dark, AppAccent.byId('amber'), look),
      isFalse,
    );
    expect(
      LookPreset.fromStorage('[{"name":" "},7,{"name":"X"}]').single.look,
      Look.defaults,
    );
    expect(LookPreset.fromStorage('nonsense'), isEmpty);
    expect(LookPreset.fromStorage(null), isEmpty);
  });

  test('presets go out as text and are read back from it', () {
    final midnight = LookPreset.builtIn.singleWhere(
      (preset) => preset.name == 'Midnight Glass',
    );
    final day = LookPreset(
      name: 'Day',
      themeMode: ThemeMode.light,
      accent: AppAccent.byId('amber'),
      look: Look.defaults
          .copyWith(corners: 20, fillSelectedTabIcons: false)
          .withColour(
            Surface.selectedTabIcons,
            Brightness.light,
            const Color(0xFF336699),
          ),
    );
    final text = LookPreset.toText([midnight, day]);
    // The look spelled out, so it reads where it is pasted.
    expect(text, contains('"pipelines": ['));
    final back = LookPreset.fromText(text);
    expect(back.map((p) => p.name), ['Midnight Glass', 'Day']);
    expect(
      back.first.matches(ThemeMode.dark, midnight.accent, midnight.look),
      isTrue,
    );
    expect(back.last.matches(ThemeMode.light, day.accent, day.look), isTrue);

    // As an agent writes one back: bare, in a code fence among words.
    final one = jsonEncode({...day.toJson(), 'name': 'Dusk'});
    expect(
      LookPreset.fromText(
        'Here it is:\n```json\n$one\n```\nEnjoy.',
      ).single.name,
      'Dusk',
    );
    expect(
      LookPreset.fromText('[$one, {"name": "No look"}]').single.name,
      'Dusk',
    );
    expect(LookPreset.fromText('{"name": "No look"}'), isEmpty);
    expect(LookPreset.fromText('just words'), isEmpty);
    expect(LookPreset.fromText('{broken'), isEmpty);
  });

  test('each surface is as built, and keeps only what differs', () {
    for (final surface in Surface.values) {
      expect(Look.defaults.effectsOf(surface), surface.stock);
    }
    expect(Look.defaults.toStorage(), '{"v":11}');
    final look = Look.defaults.withEffects(Surface.head, [
      Effect(EffectKind.luminosity),
      Effect(EffectKind.blur, {'radius': 30.0}),
    ]);
    expect(look.isDefault, isFalse);
    final back = Look.fromStorage(look.toStorage());
    expect(back, look);
    expect(back.effectsOf(Surface.head).map((e) => e.kind), [
      EffectKind.luminosity,
      EffectKind.blur,
    ]);
    expect(back.effectsOf(Surface.bar), Surface.bar.stock);
    // Reset, it is not kept at all.
    expect(look.withEffects(Surface.head, null).toStorage(), '{"v":11}');
    // Picked at its stock, it stays picked: a place built apart follows.
    final none = Look.defaults.withEffects(Surface.field, const []);
    expect(none.effectsSet(Surface.field), isTrue);
    expect(Look.fromStorage(none.toStorage()), none);
    expect(
      Look.fromStorage(none.toStorage()).effectsSet(Surface.field),
      isTrue,
    );
    // A setting put back at its stock is as one never set.
    expect(
      Effect(EffectKind.luminosity, {'contrast': 1.0}),
      Effect(EffectKind.luminosity),
    );
  });

  test(
    'message selection follows text ink until overridden for that theme',
    () {
      const selection = Surface.messageSelection;
      const custom = Color(0x443867AA);
      final look = Look.defaults.withColour(
        Surface.text,
        Brightness.dark,
        const Color(0xFFFFDDCC),
      );
      final dark = look.applyTo(AppPalette.dark, Brightness.dark);
      final light = look.applyTo(AppPalette.light, Brightness.light);
      expect(
        look.colourIn(selection, dark, Brightness.dark),
        dark.text.withValues(alpha: 0.08),
      );
      expect(
        look.colourIn(selection, light, Brightness.light),
        light.text.withValues(alpha: 0.08),
      );
      final saved = Look.fromStorage(
        look.withColour(selection, Brightness.light, custom).toStorage(),
      );
      expect(saved.colourIn(selection, light, Brightness.light), custom);
      expect(
        saved.colourIn(selection, dark, Brightness.dark),
        dark.text.withValues(alpha: 0.08),
      );
      expect(saved.colourOf(Surface.chatSelection, Brightness.light), isNull);
    },
  );

  test('each surface has a colour for each theme, kept apart', () {
    const red = Color(0xFFCC2222);
    final look = Look.defaults.withColour(Surface.panel, Brightness.dark, red);
    expect(look.colourOf(Surface.panel, Brightness.dark), red);
    expect(look.colourOf(Surface.panel, Brightness.light), isNull);
    expect(look.applyTo(AppPalette.dark, Brightness.dark).panel, red);
    expect(
      look.applyTo(AppPalette.light, Brightness.light).panel,
      AppPalette.light.panel,
    );
    expect(Look.fromStorage(look.toStorage()), look);
    // A glass's colour is its own, laid over its effects, and as built
    // follows the colour it is made of.
    expect(
      Look.defaults.colourIn(Surface.head, AppPalette.dark, Brightness.dark),
      AppPalette.dark.bg,
    );
    expect(
      Look.defaults
          .withEffects(Surface.head, [Effect(EffectKind.blur)])
          .colourIn(Surface.head, AppPalette.dark, Brightness.dark),
      AppPalette.dark.bg.withValues(alpha: 0.65),
    );
    final glass = Look.defaults.withColour(
      Surface.head,
      Brightness.dark,
      const Color(0x33FFFFFF),
    );
    expect(
      glass.colourIn(Surface.head, AppPalette.dark, Brightness.dark),
      const Color(0x33FFFFFF),
    );
    // Back to its stock, nothing is kept.
    expect(
      look.withColour(Surface.panel, Brightness.dark, null).toStorage(),
      '{"v":11}',
    );
    // Only those that are coloured are read.
    expect(
      Look.fromStorage('{"v":3,"colours":{"dark.cards":1,"dark.nope":1}}'),
      Look.defaults,
    );
  });

  test('the outlines are set per theme, at their own alpha', () {
    // As built, made of the field and the muted words, and following them.
    final built = Color.lerp(
      AppPalette.dark.field,
      AppPalette.dark.muted,
      0.26,
    );
    expect(AppPalette.dark.rim, built);
    expect(Look.defaults.applyTo(AppPalette.dark, Brightness.dark).rim, built);
    const red = Color(0xFFCC2222);
    expect(
      Look.defaults
          .withColour(Surface.field, Brightness.dark, red)
          .applyTo(AppPalette.dark, Brightness.dark)
          .rim,
      Color.lerp(red, AppPalette.dark.muted, 0.26),
    );
    // Set, it is the colour as picked, faded or not, in that theme alone.
    const faded = Color(0x40CC2222);
    final look = Look.defaults.withColour(
      Surface.outlines,
      Brightness.dark,
      faded,
    );
    final dark = look.applyTo(AppPalette.dark, Brightness.dark);
    expect(dark.rim, faded);
    expect(dark.defaultRim, built);
    final recoloured = dark.copyWith(field: red);
    expect(
      look.stockIn(Surface.outlines, recoloured, Brightness.dark),
      Color.lerp(red, AppPalette.dark.muted, 0.26),
    );
    expect(dark.copyWith(panel: red).rim, faded);
    expect(dark.lerp(dark, 0.5).rim, faded);
    expect(
      look.applyTo(AppPalette.light, Brightness.light).rim,
      AppPalette.light.rim,
    );
    expect(
      look
          .withColour(Surface.outlines, Brightness.dark, Colors.transparent)
          .applyTo(AppPalette.dark, Brightness.dark)
          .rim
          .a,
      0,
    );
    expect(Look.fromStorage(look.toStorage()), look);
  });

  test('the tab bar selection is a surface of its own, on a pipeline too', () {
    // As built, the grey it always was, whole, following the field.
    final p = AppPalette.dark;
    expect(
      Look.defaults.stockIn(Surface.selection, p, Brightness.dark),
      Color.lerp(p.field, p.muted, 0.18),
    );
    const red = Color(0xFFCC2222);
    expect(
      Look.defaults.stockIn(
        Surface.selection,
        p.copyWith(field: red),
        Brightness.dark,
      ),
      Color.lerp(red, p.muted, 0.18),
    );
    // A blur makes it a glass at the bar's 60%, its colour untouched.
    final glass = Look.defaults.withEffects(Surface.selection, [
      Effect(EffectKind.blur),
    ]);
    expect(glass.glassOf(Surface.selection), isTrue);
    expect(glass.stockIn(Surface.selection, p, Brightness.dark).a, 0.6);
    expect(glass.colourOf(Surface.selection, Brightness.dark), isNull);

    // On the bar's pipeline it is drawn with the bar's run and colour,
    // and kept so.
    const blue = Color(0x8C2244AA);
    final run = [
      Effect(EffectKind.blur, {'radius': 24.0}),
    ];
    var look = Look.defaults
        .withEffects(Surface.bar, run)
        .withColour(Surface.bar, Brightness.dark, blue)
        .savePipeline(
          'Bar',
          surface: Surface.bar,
          brightness: Brightness.dark,
          colour: blue,
        );
    look = look.using(Surface.selection, look.pipelines.single);
    expect(look.effectsOf(Surface.selection), run);
    expect(look.colourOf(Surface.selection, Brightness.dark), blue);
    expect(Look.fromStorage(look.toStorage()), look);
  });

  test('a pipeline is shared by the surfaces using it, and kept', () {
    const blue = Color(0x8C2244AA);
    final run = [
      Effect(EffectKind.color),
      Effect(EffectKind.blur, {'radius': 24.0}),
      Effect(EffectKind.noise),
    ];
    final own = Look.defaults
        .withEffects(Surface.head, run)
        .withColour(Surface.head, Brightness.dark, blue);
    // Saved from the head, the head is on it and looks as it did.
    var look = own.savePipeline(
      'Frost',
      surface: Surface.head,
      brightness: Brightness.dark,
      colour: blue,
    );
    final frost = look.pipelines.single;
    expect(frost.name, 'Frost');
    expect(look.pipelineOf(Surface.head), frost);
    expect(look.effectsOf(Surface.head), run);
    expect(look.colourOf(Surface.head, Brightness.dark), blue);
    expect(look.colourOf(Surface.head, Brightness.light), isNull);

    // The tab bar on it is drawn alike; the panel too, at its opacity,
    // without a blur as with one.
    look = look.using(Surface.bar, frost).using(Surface.panel, frost);
    expect(look.usersOf(frost), [Surface.head, Surface.bar, Surface.panel]);
    expect(look.effectsOf(Surface.bar), run);
    expect(look.colourOf(Surface.bar, Brightness.dark), blue);
    expect(look.colourOf(Surface.panel, Brightness.dark), blue);
    expect(
      look.applyTo(AppPalette.dark, Brightness.dark).panel,
      blue.withValues(alpha: 1),
    );

    // A change from any of them is the pipeline's, for all.
    look = look.withEffects(Surface.bar, [Effect(EffectKind.noise)]);
    expect(look.effectsOf(Surface.head), [Effect(EffectKind.noise)]);
    // Without a blur, none of them is a glass.
    expect(look.glassOf(Surface.head), isFalse);
    // Its colour picked whole from the panel is laid whole on all, glass
    // or not.
    look = look.withColour(
      Surface.panel,
      Brightness.light,
      const Color(0xFFEEDDCC),
    );
    expect(
      look.colourOf(Surface.head, Brightness.light),
      const Color(0xFFEEDDCC),
    );

    // Kept and read back whole.
    expect(Look.fromStorage(look.toStorage()), look);

    // Off it, a surface is its own again, as it was under it.
    expect(
      look.using(Surface.bar, null).effectsOf(Surface.bar),
      Surface.bar.stock,
    );
    final gone = look.withoutPipeline(look.pipelines.single);
    expect(gone.pipelines, isEmpty);
    expect(gone.effectsOf(Surface.head), run);
    expect(gone.colourOf(Surface.head, Brightness.dark), blue);
    expect(gone.colourOf(Surface.panel, Brightness.dark), isNull);

    // Reset puts every surface back but keeps the pipelines made.
    final reset = look.resetTo(Look.defaults);
    expect(reset.pipelines, look.pipelines);
    expect(reset.pipelineOf(Surface.head), isNull);
    expect(reset.effectsOf(Surface.head), Surface.head.stock);

    // A use of one not kept, or by a surface without effects, is dropped;
    // so is a pipeline past reading.
    expect(
      Look.fromStorage(
        '{"v":3,"pipelines":[{"id":1,"name":"A","effects":[]},{"id":"x"}],'
        '"uses":{"head":1,"tabBar":2,"text":1}}',
      ),
      // The head, a glass, has it read what is under it, as it did.
      Look(
        pipelines: [
          Pipeline(
            id: 1,
            name: 'A',
            effects: [
              Effect(EffectKind.blur, {'radius': 0.0}),
            ],
          ),
        ],
        uses: const {Surface.head: 1},
      ),
    );
    expect(look.nextPipelineId(), 2);
  });

  test('a look of before the like surfaces were one is read into them', () {
    const blue = 0xFF223344;
    final old = Look.fromStorage(
      '{"v":3,'
      '"effects":{"plus":[{"kind":"noise"}],"chatField":[{"kind":"grain"}],'
      '"ground":[{"kind":"noise"}]},'
      '"colours":{"dark.raised":$blue,"light.tabBar":2164260863,'
      '"dark.chatField":$blue},'
      '"pipelines":[{"id":1,"name":"A","effects":[]}],"uses":{"tabBar":1}}',
    );
    // The plus's run is the bar's, the tab bar's pipeline too.
    // A glass, it reads what is under it, by a blur of nothing.
    final nothing = Effect(EffectKind.blur, {'radius': 0.0});
    expect(old.effectsOf(Surface.bar), [nothing]);
    expect(old.using(Surface.bar, null).effectsOf(Surface.bar), [
      nothing,
      Effect(EffectKind.noise),
    ]);
    expect(
      old.colourOf(Surface.bar, Brightness.light),
      const Color(0x80FFFFFF),
    );
    // The raised grey is the menus'; the chat field's colour is let go,
    // its effects are the fields'.
    expect(old.colourOf(Surface.menus, Brightness.dark), const Color(blue));
    expect(old.colourOf(Surface.field, Brightness.dark), isNull);
    // Its grain is gone with the rest.
    expect(old.effectsOf(Surface.field), Surface.field.stock);
    // The sheets were drawn with the ground's effects, and still are.
    expect(old.effectsOf(Surface.popups), [Effect(EffectKind.noise)]);
    // The chat field as built leaves the fields as built.
    expect(
      Look.fromStorage(
        '{"v":3,"effects":{"chatField":[{"kind":"blur","radius":12}]}}',
      ),
      Look.defaults,
    );
    // Kept, it is read back as it is.
    expect(Look.fromStorage(old.toStorage()), old);
  });

  test('a surface with a blur is a glass, at any opacity', () {
    expect(Surface.values.where(Look.defaults.glassOf), isEmpty);
    // A blur makes the panel a glass; its colour stays as it was.
    final glass = Look.defaults.withEffects(Surface.panel, [
      Effect(EffectKind.blur),
    ]);
    expect(glass.glassOf(Surface.panel), isTrue);
    expect(glass.stockIn(Surface.panel, AppPalette.dark, Brightness.dark).a, 1);
    // So does the liquid glass; other effects alone do not.
    expect(EffectComposition.glassy([Effect(EffectKind.refraction)]), isTrue);
    expect(EffectComposition.glassy([Effect(EffectKind.noise)]), isFalse);
    // The head, a glass with a blur, is built at 65% over it; without
    // one, whole, or what passes under shows through its words.
    final frosted = Look.defaults.withEffects(Surface.head, [
      Effect(EffectKind.blur),
    ]);
    expect(frosted.glassOf(Surface.head), isTrue);
    expect(
      frosted.stockIn(Surface.head, AppPalette.dark, Brightness.dark).a,
      closeTo(0.65, 0.01),
    );
    final plain = frosted.withEffects(Surface.head, const []);
    expect(plain.glassOf(Surface.head), isFalse);
    expect(plain.stockIn(Surface.head, AppPalette.dark, Brightness.dark).a, 1);
    expect(Look.fromStorage(glass.toStorage()), glass);
    expect(Look.fromStorage(plain.toStorage()), plain);
  });

  test('the glass switches of before are read as blurs', () {
    final old = Look.fromStorage(
      '{"v":4,"glass":{"panel":true,"head":false,"bar":true,"chips":true},'
      '"effects":{"ground":[{"kind":"grain"}],"chips":[{"kind":"noise"}],'
      '"pills":[{"kind":"noise"},{"kind":"blur"}]},'
      '"colours":{"dark.panel":${0xFF102030}}}',
    );
    // Made a glass, the panel had the blur and, unset, a 60% colour.
    expect(old.effectsOf(Surface.panel), [
      Effect(EffectKind.blur, const {'radius': Surface.blur}),
    ]);
    expect(
      old.colourOf(Surface.panel, Brightness.dark),
      const Color(0xFF102030),
    );
    expect(
      old.colourOf(Surface.panel, Brightness.light)!.a,
      closeTo(0.6, 0.01),
    );
    // The head made solid had no blur, and was whole.
    expect(old.effectsOf(Surface.head), isEmpty);
    expect(old.effectsSet(Surface.head), isTrue);
    expect(old.colourOf(Surface.head, Brightness.dark)!.a, 1);
    // A glass with noise alone stays a glass, over a blur of nothing.
    expect(old.glassOf(Surface.chips), isTrue);
    expect(old.effectsOf(Surface.chips), [
      Effect(EffectKind.blur, {'radius': 0.0}),
      Effect(EffectKind.noise),
    ]);
    expect(Effects.stages(old.effectsOf(Surface.chips), ratio: 2), isEmpty);
    // A solid one with a blur in its run stays solid, the rest kept.
    expect(old.effectsOf(Surface.pills), [Effect(EffectKind.noise)]);
    // The bar, switched a glass, is as it was; the ground's grain is gone.
    expect(old.effectsOf(Surface.bar), [
      Effect(EffectKind.blur, const {'radius': Surface.blur}),
    ]);
    expect(old.effectsOf(Surface.ground), isEmpty);
    expect(Look.fromStorage(old.toStorage()), old);
  });

  test('a solid surface keeps its blur\'s brightness, in its place', () {
    final old = Look.fromStorage(
      '{"v":4,"effects":{"panel":[{"kind":"noise"},'
      '{"kind":"blur","radius":0,"brightness":0.5},{"kind":"color"}]},'
      '"pipelines":[{"id":1,"name":"Dim","effects":'
      '[{"kind":"blur","radius":8,"brightness":0.5}]}],'
      '"uses":{"pills":1}}',
    );
    expect(old.effectsOf(Surface.panel), [
      Effect(EffectKind.noise),
      Effect(EffectKind.luminosity, {'multiplier': 0.5}),
      Effect(EffectKind.color),
    ]);
    expect(old.effectsOf(Surface.pills), [
      Effect(EffectKind.luminosity, {'multiplier': 0.5}),
    ]);
    expect(old.glassOf(Surface.pills), isFalse);
    expect(
      Effects.stages(old.effectsOf(Surface.pills), ratio: 2),
      hasLength(1),
    );
  });

  test('unswitched fields on a blur pipeline stay frosted', () {
    final old = Look.fromStorage(
      '{"v":4,"pipelines":[{"id":1,"name":"Frost","effects":'
      '[{"kind":"blur","radius":12}]}],"uses":{"field":1}}',
    );
    expect(old.pipelineOf(Surface.field)!.effects, [
      Effect(EffectKind.blur, {'radius': 12.0}),
    ]);
    // Still a blur, drawn as a frost now ([Surface.frosts]).
    expect(EffectComposition.glassy(old.effectsOf(Surface.field)), isTrue);
    expect(old.glassOf(Surface.field), isFalse);
  });

  test('fields set solid keep the chat field solid, as they did', () {
    for (final kept in [
      '{"v":4,"glass":{"field":false}}',
      '{"v":4,"effects":{"field":[{"kind":"grain"}]}}',
    ]) {
      final look = Look.fromStorage(kept);
      expect(look.effectsSet(Surface.field), isTrue, reason: kept);
      expect(look.effectsOf(Surface.field), isEmpty, reason: kept);
      expect(Look.fromStorage(look.toStorage()), look);
    }
    // The switch had the chat field drawn whole.
    expect(
      Look.fromStorage(
        '{"v":4,"glass":{"field":false}}',
      ).colourOf(Surface.field, Brightness.dark)!.a,
      1,
    );
  });

  test('a pipeline is drawn on each surface as it was, split if both', () {
    final old = Look.fromStorage(
      '{"v":4,"glass":{"panel":false,"chips":true},'
      '"pipelines":['
      '{"id":1,"name":"Frost","opacity":0.4,"colours":{"dark":${0x223344}},'
      '"effects":[{"kind":"blur","radius":20},{"kind":"noise"}]},'
      '{"id":2,"name":"Speck","effects":[{"kind":"noise"}]}],'
      '"uses":{"head":1,"panel":1,"bar":1,"chips":2}}',
    );
    // The glasses keep Frost as it was, its opacity theirs.
    final frost = old.pipelineOf(Surface.head)!;
    expect(frost.id, 1);
    expect(old.pipelineOf(Surface.bar), frost);
    expect(frost.opacity, 0.4);
    expect(old.glassOf(Surface.head), isTrue);
    expect(
      old.colourOf(Surface.head, Brightness.dark),
      const Color(0xFF223344).withValues(alpha: 0.4),
    );
    // The panel, set solid, has a Frost of its own without the blur or
    // the opacity, its colour whole as it was.
    final solid = old.pipelineOf(Surface.panel)!;
    expect(solid.id, isNot(1));
    expect(solid.name, 'Frost (solid)');
    expect(solid.effects, [Effect(EffectKind.noise)]);
    expect(solid.opacity, isNull);
    expect(old.glassOf(Surface.panel), isFalse);
    expect(old.colourOf(Surface.panel, Brightness.dark)!.a, 1);
    expect(old.usersOf(frost), [Surface.head, Surface.bar]);
    // A pipeline of noise alone, on a glass only, is made one in place.
    final speck = old.pipelineOf(Surface.chips)!;
    expect(speck.id, 2);
    expect(old.glassOf(Surface.chips), isTrue);
    expect(old.colourOf(Surface.chips, Brightness.dark)!.a, closeTo(0.6, 0.01));
    expect(Look.fromStorage(old.toStorage()), old);
  });

  test('the signals are set for both themes and read by AppColors', () {
    addTearDown(() => Look.current = Look.defaults);
    expect(AppColors.overdue, Signal.overdue.stock);
    const teal = Color(0xFF119988);
    final look = Look.defaults.withSignal(Signal.overdue, teal);
    Look.current = look;
    expect(AppColors.overdue, teal);
    expect(AppColors.danger, Signal.danger.stock);
    expect(Look.fromStorage(look.toStorage()), look);
    // Set to its stock, it is as built.
    expect(
      look.withSignal(Signal.overdue, Signal.overdue.stock),
      Look.defaults,
    );
  });

  test('a glass tinted by an effect has the tint read as its colour', () {
    // As built, the one tint at its full depth: nothing set.
    final stock = Look.fromStorage(
      '{"v":2,"effects":{"head":[{"kind":"noise"},{"kind":"tint"}]}}',
    );
    expect(stock.effectsOf(Surface.head), [
      Effect(EffectKind.blur, {'radius': 0.0}),
      Effect(EffectKind.noise),
    ]);
    expect(stock.colourOf(Surface.head, Brightness.dark), isNull);
    // At half its depth, the colour at half its alpha, for either theme.
    final half = Look.fromStorage(
      '{"v":2,"effects":{"plus":[{"kind":"blur"},{"kind":"tint","depth":50}]}}',
    );
    expect(half.effectsOf(Surface.bar), [
      Effect(EffectKind.blur, const {'radius': Surface.blur}),
    ]);
    expect(half.colourOf(Surface.bar, Brightness.dark)!.a, closeTo(0.3, 0.01));
    expect(
      half.colourOf(Surface.bar, Brightness.light)!.toARGB32() & 0xFFFFFF,
      AppPalette.light.panelHi.toARGB32() & 0xFFFFFF,
    );
    // Taken out, none.
    final none = Look.fromStorage(
      '{"v":2,"effects":{"tabBar":[{"kind":"blur"}]}}',
    );
    expect(none.colourOf(Surface.bar, Brightness.dark)!.a, 0);
  });

  test('the old sliders are read into effects', () {
    // As built, before they were effects: nothing differs.
    expect(Look.fromStorage('{}'), Look.defaults);
    expect(Look.fromStorage(null), Look.defaults);
    final old = Look.fromStorage(
      '{"blur":34,"glassFill":0.5,"glassGrain":2,"cardGrain":0,'
      '"grainSize":3,"corners":6,'
      '"effects":{"tabBar":[{"kind":"noise"}]}}',
    );
    expect(old.corners, 6);
    expect(old.effectsOf(Surface.head), [
      Effect(EffectKind.blur, {'radius': 34.0}),
    ]);
    // The fill at half is the head's colour at half its alpha.
    expect(
      old.colourOf(Surface.head, Brightness.dark)!.a,
      closeTo(0.65 / 2, 0.01),
    );
    expect(old.effectsOf(Surface.field).first.number('radius'), 24);
    // The chat field's blur is the fields', so it stays frosted.
    expect(EffectComposition.glassy(old.effectsOf(Surface.field)), isTrue);
    expect(old.effectsOf(Surface.bar), [
      Effect(EffectKind.blur, {'radius': 0.0}),
      Effect(EffectKind.noise),
    ]);
    // The grains are passed over.
    expect(old.effectsSet(Surface.cards), isFalse);
    expect(old.effectsSet(Surface.ground), isFalse);
    // Kept, it is read back as it is.
    expect(Look.fromStorage(old.toStorage()), old);
  });

  test('a noise kept with its old amount keeps its strength', () {
    expect(
      effectsFromJson([
        {'kind': 'noise', 'amount': 0.7, 'lightness': 0.3, 'size': 4},
      ]),
      [
        Effect(EffectKind.noise, {'noise': 0.7}),
      ],
    );
    expect(Effect(EffectKind.noise).toJson(), {'kind': 'noise'});
    expect(EffectKind.noise.params.map((p) => p.key), ['noise', 'lightness']);
  });

  test('settings are held within what each takes', () {
    final e = Effect(EffectKind.image, {'mix': 9, 'blend': 70, 'nonsense': 1});
    expect(e['mix'], 1);
    expect(e['blend'], blendModes.length - 1);
    expect(e.toJson().containsKey('nonsense'), isFalse);
    // Unset, a setting reads its stock.
    expect(Effect(EffectKind.luminosity).number('contrast'), 1);
    // Unknown effects are passed over, the rest read.
    expect(
      effectsFromJson([
        {'kind': 'sparkles'},
        {'kind': 'luminosity', 'contrast': 1.5},
      ]),
      [
        Effect(EffectKind.luminosity, {'contrast': 1.5}),
      ],
    );
  });

  test('effects that draw nothing read no copy of the screen', () {
    expect(Effects.stages(const [], ratio: 2), isEmpty);
    expect(
      Effects.stages([
        Effect(EffectKind.blur, {'radius': 0.0}),
      ], ratio: 2),
      isEmpty,
    );
    expect(
      Effects.stages([
        Effect(EffectKind.blur),
        Effect(EffectKind.color),
      ], ratio: 2),
      hasLength(1),
    );
    // The frost draws even before the lens has been placed.
    final lens = Effect(EffectKind.refraction);
    final sigma = lens.number('blurRadius');
    expect(Effects.stages([lens], ratio: 2), [
      ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.mirror),
    ]);
    final clearLens = Effect(EffectKind.refraction).atStrength(0);
    expect(EffectComposition.placed([clearLens]), isFalse);
    expect(
      Effects.stages(
        [clearLens],
        ratio: 2,
        at: (rect: const Rect.fromLTWH(10, 10, 40, 40), radius: 8),
      ),
      isEmpty,
    );
    expect(
      Effects.stages(const [], ratio: 2, colour: const Color(0x00000000)),
      isEmpty,
    );
  });

  test('a run asked for again is handed the filters it was before', () {
    // A surface is built again on every frame of the calendar opening; new
    // filters each time were new shaders and layers drawn again for nothing.
    List<Effect> run(double radius) => [
      Effect(EffectKind.blur, {'radius': radius}),
      Effect(EffectKind.luminosity, {'shift': 0.2}),
    ];
    const tint = Color(0x80112233);
    final first = Effects.stages(run(12), ratio: 3, colour: tint);
    expect(first, isNotEmpty);
    expect(
      identical(Effects.stages(run(12), ratio: 3, colour: tint), first),
      isTrue,
    );
    // Anything else of it is built apart.
    expect(
      identical(Effects.stages(run(13), ratio: 3, colour: tint), first),
      isFalse,
    );
    expect(identical(Effects.stages(run(12), ratio: 3), first), isFalse);
    expect(
      identical(
        Effects.stages(run(12), ratio: 3, colour: tint, blurShare: 0.5),
        first,
      ),
      isFalse,
    );
    // Where it is drawn is nothing to a run without the liquid glass.
    expect(
      identical(
        Effects.stages(
          run(12),
          ratio: 3,
          colour: tint,
          at: (rect: const Rect.fromLTWH(0, 0, 10, 10), radius: 2),
        ),
        first,
      ),
      isTrue,
    );
  });

  test('grain is gone: a look kept with it passes it over', () {
    expect(
      effectsFromJson([
        {'kind': 'grain', 'depth': 10.0},
        {'kind': 'blur'},
      ]),
      [Effect(EffectKind.blur)],
    );
    for (final surface in Surface.values) {
      expect(surface.stock, isEmpty);
    }
  });

  test('a shader after a blur starts a stage of its own', () {
    expect(
      Effects.stages(
        [
          Effect(EffectKind.blur, const {'radius': Surface.blur}),
        ],
        ratio: 2,
        colour: const Color(0xA6111112),
      ),
      hasLength(1),
    );
    // Without the shaders (tests, the desktop) they draw nothing, so only
    // the blurs and colour filters stay, in one stage.
    expect(
      Effects.stages([
        Effect(EffectKind.blur),
        Effect(EffectKind.image, {'path': '/none.png'}),
        Effect(EffectKind.color),
      ], ratio: 2),
      hasLength(1),
    );
  });

  test('the head fades a plain blur, and grades the rest', () {
    expect(
      EffectComposition.plainBlur([
        Effect(EffectKind.blur, const {'radius': Surface.blur}),
      ]),
      isTrue,
    );
    expect(
      EffectComposition.plainBlur([
        Effect(EffectKind.blur, {'brightness': 0.5}),
      ]),
      isFalse,
    );
    expect(
      EffectComposition.mostBlur([
        Effect(EffectKind.blur, {'radius': 5.0}),
        Effect(EffectKind.luminosity),
        Effect(EffectKind.blur, {'radius': 9.0}),
      ]),
      9,
    );
    expect(EffectComposition.placed([Effect(EffectKind.refraction)]), isTrue);
  });

  test('luminosity at its stock changes nothing', () {
    final m = EffectComposition.luminosity();
    const identity = [
      1, 0, 0, 0, 0, //
      0, 1, 0, 0, 0,
      0, 0, 1, 0, 0,
      0, 0, 0, 1, 0,
    ];
    for (var i = 0; i < 20; i++) {
      expect(m[i], closeTo(identity[i].toDouble(), 1e-9), reason: 'at $i');
    }
    // Brightness shifted by a half is half of 255 on every colour.
    final up = EffectComposition.luminosity(shift: 0.5);
    expect(up[4], closeTo(127.5, 1e-9));
    expect(up[9], closeTo(127.5, 1e-9));
  });

  test('every blend mode has a filter', () {
    for (var i = 0; i < blendModes.length; i++) {
      expect(
        Effects.colourFilter(const Color(0x80FF0000), i),
        isA<ColorFilter>(),
      );
    }
  });

  test('the folders are set apart from the fields', () {
    const navy = 0xB31E2A44;
    final blur = Effect(EffectKind.blur, const {'radius': 20.0});
    // Set on the fields alone, the tracks stay as built: the fields'
    // grey as shipped, let half through.
    final fields = Look.defaults
        .withColour(Surface.field, Brightness.dark, const Color(navy))
        .withEffects(Surface.field, [blur]);
    expect(fields.colourOf(Surface.islands, Brightness.dark), isNull);
    expect(fields.effectsOf(Surface.islands), isEmpty);
    expect(
      fields.stockIn(
        Surface.islands,
        fields.applyTo(AppPalette.dark, Brightness.dark),
        Brightness.dark,
      ),
      AppPalette.dark.field.withValues(alpha: 0.45),
    );
    // A blur makes the tracks a glass, never the fields.
    expect(fields.glassOf(Surface.field), isFalse);
    expect(
      Look.defaults
          .withEffects(Surface.islands, [blur])
          .glassOf(Surface.islands),
      isTrue,
    );

    // A look of before, when the tracks were drawn as the fields: they are
    // given the fields' colour, effects and pipeline.
    final old = Look.fromStorage(
      '{"v":5,"effects":{"field":[{"kind":"blur","radius":20}]},'
      '"colours":{"dark.field":$navy},'
      '"pipelines":[{"id":1,"name":"Frost","effects":[]}],'
      '"uses":{"field":1}}',
    );
    expect(old.effectsOf(Surface.islands), old.effectsOf(Surface.field));
    expect(old.pipelineOf(Surface.islands)!.id, 1);
    expect(
      old.colourOf(Surface.islands, Brightness.dark),
      old.colourOf(Surface.field, Brightness.dark),
    );
    expect(Look.fromStorage(old.toStorage()), old);
    // Set apart once read, the tracks are left as they are.
    final since = Look.fromStorage(fields.toStorage());
    expect(since.effectsOf(Surface.islands), isEmpty);
  });

  test('what was set on the folders is the islands\'', () {
    const navy = 0xB31E2A44;
    final old = Look.fromStorage(
      '{"v":6,"effects":{"folders":[{"kind":"blur","radius":20}]},'
      '"colours":{"dark.folders":$navy}}',
    );
    expect(old.colourOf(Surface.islands, Brightness.dark), const Color(navy));
    expect(old.effectsOf(Surface.islands), [
      Effect(EffectKind.blur, const {'radius': 20.0}),
    ]);
    expect(old.toStorage(), isNot(contains('folders')));
    expect(Look.fromStorage(old.toStorage()), old);
    // And the pipeline they were on.
    final piped = Look.fromStorage(
      '{"v":6,"pipelines":[{"id":1,"name":"Frost","effects":[]}],'
      '"uses":{"folders":1}}',
    );
    expect(piped.pipelineOf(Surface.islands)!.id, 1);
  });

  test('older looks carry field and card settings to their chat surfaces', () {
    final old = Look.fromStorage(
      '{"v":7,"effects":{"field":[],"chatCards":[{"kind":"noise"}]},'
      '"colours":{"dark.field":4280693829,"light.chatCards":4293850623},'
      '"pipelines":[{"id":1,"name":"Frost","effects":[{"kind":"blur"}]}],'
      '"uses":{"chatCards":1}}',
    );
    expect(old.effectsSet(Surface.messageBar), isTrue);
    expect(old.effectsOf(Surface.messageBar), isEmpty);
    expect(
      old.colourOf(Surface.messageBar, Brightness.dark),
      old.colourOf(Surface.field, Brightness.dark),
    );
    expect(
      old.colourOf(Surface.usageLimit, Brightness.light),
      old.colourOf(Surface.chatCards, Brightness.light),
    );
    expect(old.pipelineOf(Surface.usageLimit)?.id, 1);
    expect(old.using(Surface.usageLimit, null).effectsOf(Surface.usageLimit), [
      Effect(EffectKind.noise),
    ]);
    final edited = old.withColour(Surface.messageBar, Brightness.dark, null);
    final saved = Look.fromStorage(edited.toStorage());
    expect(saved, edited);
    expect(saved.colourOf(Surface.field, Brightness.dark), isNotNull);
    expect(saved.colourOf(Surface.messageBar, Brightness.dark), isNull);
  });

  test('the message bar keeps the Fields pipeline opacity from v7', () {
    const darkBase = Color(0xFF263445);
    const lightBase = Color(0xFFE6E6EB);
    const localLight = Color(0xA0FFFFFF);
    const localChips = Color(0x60FFFFFF);
    final old = Look.fromStorage(
      jsonEncode({
        'v': 7,
        'colours': {
          'light.field': localLight.toARGB32(),
          'dark.chips': localChips.toARGB32(),
        },
        'pipelines': [
          {
            'id': 12,
            'name': 'Fields',
            'colours': {
              'dark': darkBase.toARGB32(),
              'light': lightBase.toARGB32(),
            },
            'effects': [],
          },
        ],
        'uses': {'field': 12, 'chips': 12},
      }),
    );
    final pipeline = old.pipelines.single;
    expect(pipeline.id, 12);
    expect(pipeline.opacity, isNull);
    expect(old.usersOf(pipeline), [
      Surface.field,
      Surface.chips,
      Surface.islandSelection,
      Surface.messageBar,
    ]);
    expect(old.pipelineOf(Surface.messageBar)?.id, 12);
    expect(old.effectsOf(Surface.messageBar), isEmpty);
    final migrated = old.colourOf(Surface.messageBar, Brightness.dark)!;
    expect(migrated.a, 1);
    expect(migrated, darkBase);
    expect(old.colourOf(Surface.field, Brightness.dark), darkBase);
    expect(
      old.colourOf(Surface.messageBar, Brightness.light),
      lightBase.withValues(alpha: localLight.a),
    );
    expect(
      old.colourOf(Surface.chips, Brightness.dark),
      darkBase.withValues(alpha: localChips.a),
    );
    expect(Look.fromStorage(old.toStorage()), old);
    const newBase = Color(0xFF3366CC);
    final edited = old.withPipeline(
      pipeline.withBase(Brightness.dark, newBase),
    );
    expect(edited.colourOf(Surface.messageBar, Brightness.dark), newBase);
  });

  test('v8 buttons and island selection retain their earlier appearance', () {
    final old = Look.fromStorage('''
      {"v":8,
       "colours":{"dark.pills":4281558681,"light.pills":2868903935},
       "effects":{"pills":[{"kind":"noise"}]},
       "pipelines":[{"id":1,"name":"Frost","colours":{"dark":2245734},
                     "opacity":0.55,"effects":[{"kind":"blur"}]}],
       "uses":{"chips":1}}
      ''');
    for (final (source, target) in [
      (Surface.pills, Surface.buttons),
      (Surface.chips, Surface.islandSelection),
    ]) {
      for (final brightness in Brightness.values) {
        expect(
          old.colourOf(target, brightness),
          old.colourOf(source, brightness),
        );
      }
      expect(old.effectsOf(target), old.effectsOf(source));
      expect(old.pipelineOf(target), old.pipelineOf(source));
    }

    final reset = old
        .withColour(Surface.buttons, Brightness.dark, null)
        .using(Surface.islandSelection, null);
    final reloaded = Look.fromStorage(reset.toStorage());
    expect(reloaded.colourOf(Surface.buttons, Brightness.dark), isNull);
    expect(reloaded.colourOf(Surface.pills, Brightness.dark), isNotNull);
    expect(reloaded.pipelineOf(Surface.islandSelection), isNull);
    expect(reloaded.pipelineOf(Surface.chips)?.id, 1);
  });

  test(
    'v9 chat islands carry over both themes, effects and pipeline links',
    () {
      final old = Look.fromStorage('''
      {"v":9,
       "colours":{"dark.islands":2351705137,"light.islands":2582046443},
       "effects":{"islands":[{"kind":"noise"}]},
       "pipelines":[{"id":1,"name":"Frost","effects":[{"kind":"blur"}]}],
       "uses":{"islands":1}}
      ''');
      final own = old.withoutPipeline(old.pipelines.single);
      for (final look in [old, own]) {
        for (final brightness in Brightness.values) {
          expect(
            look.colourOf(Surface.chatIslands, brightness),
            look.colourOf(Surface.islands, brightness),
          );
        }
        expect(
          look.effectsOf(Surface.chatIslands),
          look.effectsOf(Surface.islands),
        );
        expect(
          look.pipelineOf(Surface.chatIslands),
          look.pipelineOf(Surface.islands),
        );
      }
    },
  );

  for (final customised in [false, true]) {
    test('v10 merges tab surfaces with Islands customised: $customised', () {
      const islands = Surface.islands;
      const chat = Surface.chatIslands;
      const dark = Brightness.dark;
      const light = Brightness.light;
      const common = Color(0xB31E2A44);
      const projectDark = Color(0xCC233F60);
      const projectLight = Color(0xCC233F61);
      const chatColour = Color(0xCC542871);
      final look = Look.fromStorage(
        jsonEncode({
          'v': 10,
          'colours': {
            if (customised) 'dark.islands': common.toARGB32(),
            'dark.chatListIslands': projectDark.toARGB32(),
            'light.chatListIslands': projectLight.toARGB32(),
            'dark.chatIslands': chatColour.toARGB32(),
          },
          'effects': {
            'chatListIslands': [
              {'kind': 'noise'},
            ],
            'chatIslands': [],
          },
          'pipelines': [
            {
              'id': 1,
              'name': 'Project glass',
              'effects': [
                {'kind': 'blur'},
              ],
            },
          ],
          'uses': {'chatListIslands': 1},
        }),
      );

      expect(look.colourOf(islands, dark), customised ? common : projectDark);
      expect(look.colourOf(islands, light), customised ? null : projectLight);
      expect(look.pipelineOf(islands)?.id, customised ? null : 1);
      expect(look.colourOf(chat, dark), chatColour);
      expect(look.pipelineOf(chat), isNull);
      expect(look.effectsOf(chat), isEmpty);
      if (!customised) {
        expect(look.effectsOf(islands).single.kind, EffectKind.blur);
        final unlinked = look.withoutPipeline(look.pipelines.single);
        expect(unlinked.effectsOf(islands).single.kind, EffectKind.noise);
      }

      final stored = look.toStorage();
      expect(stored, isNot(contains('chatListIslands')));
      expect(Look.fromStorage(stored), look);
    });
  }

  test('every effect, setting and choice has its words', () {
    final keys = <String>{
      'fx_islands',
      for (final group in SurfaceGroup.values) 'fx_group_${group.name}',
      for (final surface in Surface.values) 'fx_surface_${surface.name}',
      for (final kind in EffectKind.values) ...[
        'fx_e_${kind.name}',
        'fx_h_${kind.name}',
        for (final param in kind.params) ...[
          'fx_p_${param.key}',
          for (final choice in param.choices) 'fx_c_$choice',
        ],
      ],
    };
    for (final key in keys) {
      expect(en.containsKey(key), isTrue, reason: key);
    }
    S.use('en');
    expect(EffectKind.refraction.label(S.current), 'Liquid glass');
  });
}
