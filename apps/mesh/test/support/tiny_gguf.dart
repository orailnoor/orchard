import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Six synthetic Llama blocks let tests exercise real loading, decoding and
// layer splitting without a download. All embeddings are identical and the
// output layer favors 'a'. The model has no language understanding.
Future<String> writeTinyGguf(Directory directory) async {
  final file = File('${directory.path}/synthetic.gguf');
  final header = BytesBuilder();
  final data = BytesBuilder();
  void u32(int value) =>
      header.add(Uint32List.fromList([value]).buffer.asUint8List());
  void u64(int value) =>
      header.add(Uint64List.fromList([value]).buffer.asUint8List());
  void string(String value) {
    final bytes = utf8.encode(value);
    u64(bytes.length);
    header.add(bytes);
  }

  final tokens = [
    '<unk>',
    '<s>',
    '</s>',
    for (var i = 0; i < 256; i++)
      '<0x${i.toRadixString(16).toUpperCase().padLeft(2, '0')}>',
    '▁',
    'a',
    'b',
  ];
  final fields = <String, Object>{
    'general.architecture': 'llama',
    'general.name': 'Orchard synthetic',
    'llama.context_length': 512,
    'llama.block_count': 6,
    'llama.embedding_length': 64,
    'llama.feed_forward_length': 128,
    'llama.attention.head_count': 2,
    'llama.attention.head_count_kv': 2,
    'llama.attention.layer_norm_rms_epsilon': 1e-5,
    'tokenizer.ggml.model': 'llama',
    'tokenizer.ggml.tokens': tokens,
    'tokenizer.ggml.scores': Float32List(tokens.length),
    'tokenizer.ggml.token_type': Int32List.fromList([
      2,
      3,
      3,
      ...List.filled(256, 6),
      1,
      1,
      1,
    ]),
    'tokenizer.ggml.bos_token_id': 1,
    'tokenizer.ggml.eos_token_id': 2,
  };
  final tensors = <String, List<int>>{
    'token_embd': [64, tokens.length],
    'output': [64, tokens.length],
    'output_norm': [64],
    for (var i = 0; i < 6; i++) ...{
      for (final name in ['attn_norm', 'ffn_norm']) 'blk.$i.$name': [64],
      for (final name in ['attn_q', 'attn_k', 'attn_v', 'attn_output'])
        'blk.$i.$name': [64, 64],
      for (final name in ['ffn_gate', 'ffn_up']) 'blk.$i.$name': [64, 128],
      'blk.$i.ffn_down': [128, 64],
    },
  };
  header.add(ascii.encode('GGUF'));
  u32(3);
  u64(tensors.length);
  u64(fields.length);
  for (final MapEntry(:key, :value) in fields.entries) {
    string(key);
    switch (value) {
      case String():
        u32(8);
        string(value);
      case int():
        u32(4);
        u32(value);
      case double():
        u32(6);
        header.add(Float32List.fromList([value]).buffer.asUint8List());
      case List<String>():
        u32(9);
        u32(8);
        u64(value.length);
        value.forEach(string);
      case TypedData():
        u32(9);
        u32(value is Int32List ? 5 : 6);
        u64(value.lengthInBytes ~/ 4);
        header.add(value.buffer.asUint8List());
      default:
        throw StateError('Unknown GGUF field $key');
    }
  }
  for (final MapEntry(key: name, value: shape) in tensors.entries) {
    string('$name.weight');
    u32(shape.length);
    shape.forEach(u64);
    u32(0); // F32
    u64(data.length);
    final values = Float32List(shape.reduce((a, b) => a * b));
    if (name == 'output') {
      final offset = tokens.indexOf('a') * 64;
      values.fillRange(offset, offset + 64, 1);
    } else {
      values.fillRange(0, values.length, shape.length == 1 ? 1 : 0.01);
    }
    data.add(values.buffer.asUint8List());
  }
  header.add(Uint8List((-header.length) % 32));
  header.add(data.takeBytes());
  await file.writeAsBytes(header.takeBytes());
  return file.path;
}
