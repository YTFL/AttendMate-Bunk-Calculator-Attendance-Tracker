import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../location/location_model.dart';
import 'subject_model.dart';

const Uuid _uuid = Uuid();

class ElectiveOptionDraft {
  final String id;
  final TextEditingController nameController;
  final TextEditingController acronymController;
  final TextEditingController roomController;
  final TextEditingController blockController;
  Color color;
  LocationConfig? selectedLocation;

  ElectiveOptionDraft({
    String? id,
    String initialName = '',
    String initialAcronym = '',
    String initialRoom = '',
    String initialBlock = '',
    required this.color,
    this.selectedLocation,
  })  : id = id ?? _uuid.v4(),
        nameController = TextEditingController(text: initialName),
        acronymController = TextEditingController(text: initialAcronym),
        roomController = TextEditingController(text: initialRoom),
        blockController = TextEditingController(text: initialBlock);

  factory ElectiveOptionDraft.fromOption(ElectiveOption option) {
    return ElectiveOptionDraft(
      id: option.id,
      initialName: option.name,
      initialAcronym: option.acronym ?? '',
      initialRoom: option.room ?? '',
      initialBlock: option.block ?? '',
      color: option.color,
    );
  }

  ElectiveOption toOption({String? fallbackRoom, String? fallbackBlock, String? fallbackLocationId}) {
    final optName = nameController.text.trim();
    final optAcronym = acronymController.text.trim().isNotEmpty ? acronymController.text.trim() : null;
    final optRoom = roomController.text.trim().isNotEmpty
        ? roomController.text.trim()
        : (selectedLocation?.name ?? fallbackRoom);
    final optBlock = blockController.text.trim().isNotEmpty
        ? blockController.text.trim()
        : (selectedLocation?.block ?? fallbackBlock);
    final optLocId = selectedLocation?.id ?? fallbackLocationId;

    return ElectiveOption(
      id: id,
      name: optName,
      acronym: optAcronym,
      color: color,
      locationId: optLocId,
      room: optRoom,
      block: optBlock,
    );
  }

  void dispose() {
    nameController.dispose();
    acronymController.dispose();
    roomController.dispose();
    blockController.dispose();
  }
}
