import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/services/comfyui_service.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_graph.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_store.dart';
import 'package:novelai_harness/data/services/png_isolate_codec.dart';

Map<String, Map<String, dynamic>> _sampleSdxlGraph() => {
  '4': {
    'class_type': 'CheckpointLoaderSimple',
    'inputs': {'ckpt_name': 'illustrious_v1.safetensors'},
  },
  '5': {
    'class_type': 'EmptyLatentImage',
    'inputs': {'width': 832, 'height': 1216, 'batch_size': 1},
  },
  '6': {
    'class_type': 'CLIPTextEncode',
    'inputs': {
      'text': '1girl, solo',
      'clip': ['4', 1],
    },
  },
  '7': {
    'class_type': 'CLIPTextEncode',
    'inputs': {
      'text': 'lowres, bad anatomy',
      'clip': ['4', 1],
    },
  },
  '3': {
    'class_type': 'KSampler',
    'inputs': {
      'seed': 123,
      'steps': 28,
      'cfg': 6.0,
      'sampler_name': 'euler_ancestral',
      'scheduler': 'normal',
      'denoise': 1.0,
      'model': ['4', 0],
      'positive': ['6', 0],
      'negative': ['7', 0],
      'latent_image': ['5', 0],
    },
  },
  '8': {
    'class_type': 'VAEDecode',
    'inputs': {
      'samples': ['3', 0],
      'vae': ['4', 2],
    },
  },
  '9': {
    'class_type': 'SaveImage',
    'inputs': {
      'filename_prefix': 'ComfyUI',
      'images': ['8', 0],
    },
  },
};

Map<String, Map<String, dynamic>> _sampleFluxGraph() => {
  '10': {
    'class_type': 'UNETLoader',
    'inputs': {
      'unet_name': 'flux1-dev.safetensors',
      'weight_dtype': 'fp8_e4m3fn',
    },
  },
  '11': {
    'class_type': 'DualCLIPLoader',
    'inputs': {
      'clip_name1': 'clip_l.safetensors',
      'clip_name2': 't5xxl_fp8.safetensors',
      'type': 'flux',
    },
  },
  '12': {
    'class_type': 'VAELoader',
    'inputs': {'vae_name': 'ae.safetensors'},
  },
  '13': {
    'class_type': 'CLIPTextEncode',
    'inputs': {
      'text': 'cyberpunk city',
      'clip': ['11', 0],
    },
  },
  '14': {
    'class_type': 'FluxGuidance',
    'inputs': {
      'guidance': 3.5,
      'conditioning': ['13', 0],
    },
  },
  '15': {
    'class_type': 'BasicGuider',
    'inputs': {
      'model': ['10', 0],
      'conditioning': ['14', 0],
    },
  },
  '16': {
    'class_type': 'RandomNoise',
    'inputs': {'noise_seed': 999},
  },
  '17': {
    'class_type': 'KSamplerSelect',
    'inputs': {'sampler_name': 'euler'},
  },
  '18': {
    'class_type': 'BasicScheduler',
    'inputs': {
      'scheduler': 'simple',
      'steps': 20,
      'denoise': 1.0,
      'model': ['10', 0],
    },
  },
  '19': {
    'class_type': 'EmptySD3LatentImage',
    'inputs': {'width': 1024, 'height': 1024, 'batch_size': 1},
  },
  '20': {
    'class_type': 'SamplerCustomAdvanced',
    'inputs': {
      'noise': ['16', 0],
      'guider': ['15', 0],
      'sampler': ['17', 0],
      'sigmas': ['18', 0],
      'latent_image': ['19', 0],
    },
  },
};

Uint8List _buildMinimalPngWithText(Map<String, String> textChunks) {
  final builder = BytesBuilder(copy: false);
  builder.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  // 1x1 minimal IHDR
  PngIsolateCodec.writeChunk(
    builder,
    'IHDR',
    Uint8List.fromList(const [0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0]),
  );
  for (final entry in textChunks.entries) {
    final chunkData = BytesBuilder(copy: false)
      ..add(latin1.encode(entry.key))
      ..addByte(0)
      ..add(utf8.encode(entry.value));
    PngIsolateCodec.writeChunk(builder, 'tEXt', chunkData.toBytes());
  }
  PngIsolateCodec.writeChunk(builder, 'IEND', Uint8List(0));
  return builder.toBytes();
}

void main() {
  group('ComfyUiWorkflowGraph 拓扑分析与解析', () {
    test('SDXL KSampler 工作流自动识别全部核心槽位与模型组件', () {
      final graph = _sampleSdxlGraph();
      final bindings = ComfyUiWorkflowGraph.detectBindings(graph);

      expect(bindings.samplerNodeId, '3');
      expect(
        bindings.positivePrompt,
        const ComfyUiSlotRef(nodeId: '6', field: 'text'),
      );
      expect(
        bindings.negativePrompt,
        const ComfyUiSlotRef(nodeId: '7', field: 'text'),
      );
      expect(bindings.resolutionNodeId, '5');
      expect(
        bindings.stepsSlot,
        const ComfyUiSlotRef(nodeId: '3', field: 'steps'),
      );
      expect(bindings.cfgSlot, const ComfyUiSlotRef(nodeId: '3', field: 'cfg'));
      expect(
        bindings.seedSlot,
        const ComfyUiSlotRef(nodeId: '3', field: 'seed'),
      );
      expect(
        bindings.samplerNameSlot,
        const ComfyUiSlotRef(nodeId: '3', field: 'sampler_name'),
      );
      expect(
        bindings.schedulerSlot,
        const ComfyUiSlotRef(nodeId: '3', field: 'scheduler'),
      );
      expect(bindings.modelSourceNodeId, '4');
      expect(bindings.modelSourceOutputIndex, 0);
      expect(bindings.clipSourceNodeId, '4');
      expect(bindings.clipSourceOutputIndex, 1);

      final components = ComfyUiWorkflowGraph.detectModelComponents(graph);
      expect(components, hasLength(1));
      expect(components.first.kind, ComfyUiModelComponentKind.checkpoint);
      expect(components.first.field, 'ckpt_name');
      expect(components.first.defaultValue, 'illustrious_v1.safetensors');
    });

    test('Flux SamplerCustomAdvanced 工作流自动追踪模块化采样参数与 UNET/TE/VAE 组件', () {
      final graph = _sampleFluxGraph();
      final bindings = ComfyUiWorkflowGraph.detectBindings(graph);

      expect(bindings.samplerNodeId, '20');
      expect(
        bindings.positivePrompt,
        const ComfyUiSlotRef(nodeId: '13', field: 'text'),
      );
      expect(bindings.negativePrompt, isNull);
      expect(bindings.resolutionNodeId, '19');
      expect(
        bindings.stepsSlot,
        const ComfyUiSlotRef(nodeId: '18', field: 'steps'),
      );
      expect(
        bindings.schedulerSlot,
        const ComfyUiSlotRef(nodeId: '18', field: 'scheduler'),
      );
      expect(
        bindings.samplerNameSlot,
        const ComfyUiSlotRef(nodeId: '17', field: 'sampler_name'),
      );
      expect(
        bindings.seedSlot,
        const ComfyUiSlotRef(nodeId: '16', field: 'noise_seed'),
      );
      expect(
        bindings.cfgSlot,
        const ComfyUiSlotRef(nodeId: '14', field: 'guidance'),
      );
      expect(bindings.modelSourceNodeId, '10');
      expect(bindings.clipSourceNodeId, '11');
      expect(bindings.clipSourceOutputIndex, 0);

      final components = ComfyUiWorkflowGraph.detectModelComponents(graph);
      expect(components.map((c) => c.kind).toList(), [
        ComfyUiModelComponentKind.unet,
        ComfyUiModelComponentKind.clip,
        ComfyUiModelComponentKind.clip,
        ComfyUiModelComponentKind.vae,
      ]);
      expect(components.map((c) => c.field).toList(), [
        'unet_name',
        'clip_name1',
        'clip_name2',
        'vae_name',
      ]);
    });

    test('compileForExecution 覆写参数、模型组件并无损注入多条动态 LoRA 链', () {
      final graph = _sampleSdxlGraph();
      final preset = ComfyUiWorkflowPreset(
        id: 'wf_1',
        name: 'SDXL',
        apiGraph: graph,
        bindings: ComfyUiWorkflowGraph.detectBindings(graph),
        modelOverrides: const {'4::ckpt_name': 'pony_v6.safetensors'},
        loras: const [
          ComfyUiLoraEntry(
            id: 'l1',
            name: 'style_a.safetensors',
            strengthModel: 0.8,
            strengthClip: 0.6,
          ),
          ComfyUiLoraEntry(
            id: 'l2',
            name: 'disabled.safetensors',
            enabled: false,
          ),
          ComfyUiLoraEntry(
            id: 'l3',
            name: 'detail_b.safetensors',
            strengthModel: 0.5,
            strengthClip: 0.5,
          ),
        ],
        createdAt: DateTime(2027),
        updatedAt: DateTime(2027),
      );

      final compiled = ComfyUiWorkflowGraph.compileForExecution(
        preset: preset,
        input: const ComfyUiCompileInput(
          positivePrompt: 'masterpiece, 1girl',
          negativePrompt: 'worst quality',
          width: 1024,
          height: 1024,
          steps: 32,
          cfg: 5.5,
          seed: 777,
          samplerName: 'dpmpp_2m',
          scheduler: 'karras',
        ),
      );

      // 原模板不可变
      expect(
        (preset.apiGraph['4']!['inputs'] as Map)['ckpt_name'],
        'illustrious_v1.safetensors',
      );
      expect(
        (compiled['4']!['inputs'] as Map)['ckpt_name'],
        'pony_v6.safetensors',
      );
      expect((compiled['6']!['inputs'] as Map)['text'], 'masterpiece, 1girl');
      expect((compiled['7']!['inputs'] as Map)['text'], 'worst quality');
      expect((compiled['5']!['inputs'] as Map)['width'], 1024);
      expect((compiled['5']!['inputs'] as Map)['height'], 1024);
      expect((compiled['3']!['inputs'] as Map)['steps'], 32);
      expect((compiled['3']!['inputs'] as Map)['cfg'], 5.5);
      expect((compiled['3']!['inputs'] as Map)['seed'], 777);
      expect((compiled['3']!['inputs'] as Map)['sampler_name'], 'dpmpp_2m');
      expect((compiled['3']!['inputs'] as Map)['scheduler'], 'karras');

      // 注入 2 个启用 LoRA（跳过了 disabled）
      final loraNodes = compiled.entries
          .where((e) => e.value['class_type'] == 'LoraLoader')
          .toList();
      expect(loraNodes, hasLength(2));
      final firstLoraId = loraNodes.first.key;
      final secondLoraId = loraNodes.last.key;

      final firstInputs = loraNodes.first.value['inputs'] as Map;
      expect(firstInputs['lora_name'], 'style_a.safetensors');
      expect(firstInputs['model'], ['4', 0]);
      expect(firstInputs['clip'], ['4', 1]);
      expect(firstInputs['strength_model'], 0.8);
      expect(firstInputs['strength_clip'], 0.6);

      final secondInputs = loraNodes.last.value['inputs'] as Map;
      expect(secondInputs['lora_name'], 'detail_b.safetensors');
      expect(secondInputs['model'], [firstLoraId, 0]);
      expect(secondInputs['clip'], [firstLoraId, 1]);

      // 下游 KSampler 与正负向 CLIPTextEncode 全部重接到链尾 LoRA
      expect((compiled['3']!['inputs'] as Map)['model'], [secondLoraId, 0]);
      expect((compiled['6']!['inputs'] as Map)['clip'], [secondLoraId, 1]);
      expect((compiled['7']!['inputs'] as Map)['clip'], [secondLoraId, 1]);
    });

    test('无 CLIP 源时动态 LoRA 自动退化为 LoraLoaderModelOnly', () {
      final graph = <String, Map<String, dynamic>>{
        '1': {
          'class_type': 'UNETLoader',
          'inputs': {'unet_name': 'model.safetensors'},
        },
        '2': {
          'class_type': 'KSampler',
          'inputs': {
            'seed': 1,
            'steps': 10,
            'cfg': 1.0,
            'sampler_name': 'euler',
            'scheduler': 'simple',
            'denoise': 1.0,
            'model': ['1', 0],
          },
        },
      };
      final preset = ComfyUiWorkflowPreset(
        id: 'wf_no_clip',
        name: 'NoClip',
        apiGraph: graph,
        bindings: ComfyUiWorkflowGraph.detectBindings(graph),
        loras: const [
          ComfyUiLoraEntry(
            id: 'l1',
            name: 'turbo.safetensors',
            strengthModel: 0.9,
          ),
        ],
        createdAt: DateTime(2027),
        updatedAt: DateTime(2027),
      );

      final compiled = ComfyUiWorkflowGraph.compileForExecution(
        preset: preset,
        input: const ComfyUiCompileInput(
          positivePrompt: '',
          negativePrompt: '',
          width: 512,
          height: 512,
          steps: 10,
          cfg: 1.0,
          seed: 42,
        ),
      );

      final injected = compiled.entries
          .where((e) => e.value['class_type'] == 'LoraLoaderModelOnly')
          .toList();
      expect(injected, hasLength(1));
      expect((compiled['2']!['inputs'] as Map)['model'], [
        injected.first.key,
        0,
      ]);
    });

    test('从 ComfyUI PNG 元数据提取 API 图与 LiteGraph 坐标布局', () {
      final png = _buildMinimalPngWithText({
        'prompt': jsonEncode(_sampleSdxlGraph()),
        'workflow': jsonEncode({
          'nodes': [
            {
              'id': 4,
              'pos': [100, 200],
              'size': [300, 120],
              'title': 'My Checkpoint',
            },
            {
              'id': 3,
              'pos': {'0': 500, '1': 240},
              'size': {'0': 320, '1': 260},
            },
          ],
        }),
      });

      final preset = ComfyUiWorkflowGraph.extractPresetFromBytes(
        png,
        id: 'wf_png',
      );
      expect(preset.name, 'illustrious_v1');
      expect(preset.apiGraph.length, 7);
      expect(preset.nodeLayouts['4']?.title, 'My Checkpoint');
      expect(preset.nodeLayouts['3']?.width, 320.0);
      // 其余缺少坐标的节点也自动补齐了布局
      expect(preset.nodeLayouts.length, 7);
    });

    test('导入编辑器 UI 格式 JSON 时给出明确错误提示', () {
      final uiOnlyJson = jsonEncode({
        'last_node_id': 9,
        'nodes': [
          {'id': 4, 'type': 'CheckpointLoaderSimple'},
        ],
        'links': const <Object>[],
      });

      expect(
        () => ComfyUiWorkflowGraph.extractPresetFromApiJsonString(
          uiOnlyJson,
          id: 'bad',
        ),
        throwsA(
          isA<ComfyUiException>().having(
            (e) => e.message,
            'message',
            contains('Export API'),
          ),
        ),
      );
    });
  });

  group('ComfyUiService 原生 REST 与 WebSocket 解析', () {
    test('fetchServerInfo 解析 /system_stats 服务端与 GPU 显存', () async {
      final service = ComfyUiService(
        baseUrl: 'http://127.0.0.1:8188/',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/system_stats');
          return http.Response(
            jsonEncode({
              'system': {
                'os': 'nt',
                'comfyui_version': '0.3.18',
                'pytorch_version': '2.6.0+cu124',
              },
              'devices': [
                {
                  'name': 'cuda:0 NVIDIA GeForce RTX 4090',
                  'vram_total': 25757220864,
                  'vram_free': 20000000000,
                },
              ],
            }),
            200,
          );
        }),
      );

      final info = await service.fetchServerInfo();
      expect(info.baseUrl, 'http://127.0.0.1:8188');
      expect(info.comfyUiVersion, '0.3.18');
      expect(info.deviceName, contains('RTX 4090'));
      expect(info.vramTotalBytes, 25757220864);
    });

    test(
      'fetchOptionCatalog 并行拉取 KSampler / LoraLoader 与自定义加载器枚举（兼容 V3 COMBO）',
      () async {
        final service = ComfyUiService(
          baseUrl: 'http://127.0.0.1:8188',
          httpClient: MockClient((request) async {
            switch (request.url.path) {
              case '/object_info/KSampler':
                return http.Response(
                  jsonEncode({
                    'KSampler': {
                      'input': {
                        'required': {
                          'sampler_name': [
                            ['euler', 'dpmpp_2m'],
                          ],
                          'scheduler': [
                            'COMBO',
                            {
                              'options': ['normal', 'karras', 'simple'],
                            },
                          ],
                        },
                      },
                    },
                  }),
                  200,
                );
              case '/object_info/LoraLoader':
                return http.Response(
                  jsonEncode({
                    'LoraLoader': {
                      'input': {
                        'required': {
                          'lora_name': [
                            ['style_a.safetensors', 'detail_b.safetensors'],
                          ],
                        },
                      },
                    },
                  }),
                  200,
                );
              case '/object_info/UNETLoader':
                return http.Response(
                  jsonEncode({
                    'UNETLoader': {
                      'input': {
                        'required': {
                          'unet_name': [
                            ['flux1-dev.safetensors', 'qwen-image.safetensors'],
                          ],
                        },
                      },
                    },
                  }),
                  200,
                );
              default:
                return http.Response('{}', 404);
            }
          }),
        );

        final catalog = await service.fetchOptionCatalog(
          extraNodeClasses: const {'UNETLoader', 'MissingCustomNode'},
        );
        expect(catalog.samplers, ['euler', 'dpmpp_2m']);
        expect(catalog.schedulers, ['normal', 'karras', 'simple']);
        expect(catalog.loras, ['style_a.safetensors', 'detail_b.safetensors']);
        expect(catalog.optionsFor('UNETLoader', 'unet_name'), [
          'flux1-dev.safetensors',
          'qwen-image.safetensors',
        ]);
      },
    );

    test('captureLatestWorkflow 按最高执行序号选取最近一次运行并提取原画布布局', () async {
      final service = ComfyUiService(
        baseUrl: 'http://127.0.0.1:8188',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/history');
          return http.Response(
            jsonEncode({
              'old-id': {
                'prompt': [
                  1,
                  'old-id',
                  _sampleSdxlGraph(),
                  const <String, dynamic>{},
                ],
              },
              'new-id': {
                'prompt': [
                  5,
                  'new-id',
                  _sampleFluxGraph(),
                  {
                    'extra_pnginfo': {
                      'workflow': {
                        'nodes': [
                          {
                            'id': 10,
                            'pos': [40, 80],
                            'size': [280, 100],
                            'title': 'Flux UNET',
                          },
                        ],
                      },
                    },
                  },
                ],
              },
            }),
            200,
          );
        }),
      );

      final preset = await service.captureLatestWorkflow(id: 'wf_cap');
      expect(preset.name, 'flux1-dev');
      expect(preset.bindings.samplerNodeId, '20');
      expect(preset.nodeLayouts['10']?.title, 'Flux UNET');
    });

    test(
      'queuePrompt / interrupt / deleteFromQueue / fetchViewImageBytes 正确编码请求',
      () async {
        final calls = <String>[];
        final service = ComfyUiService(
          baseUrl: 'http://127.0.0.1:8188',
          httpClient: MockClient((request) async {
            calls.add('${request.method} ${request.url.path}');
            if (request.url.path == '/prompt') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['client_id'], 'cid-1');
              return http.Response(
                jsonEncode({
                  'prompt_id': 'pid-42',
                  'number': 7,
                  'node_errors': const <String, dynamic>{},
                }),
                200,
              );
            }
            if (request.url.path == '/interrupt') {
              return http.Response('', 200);
            }
            if (request.url.path == '/queue') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['delete'], ['pid-42']);
              return http.Response('', 200);
            }
            if (request.url.path == '/view') {
              expect(request.url.queryParameters['filename'], 'out_001.png');
              expect(request.url.queryParameters['type'], 'output');
              return http.Response.bytes(const [9, 8, 7], 200);
            }
            fail('unexpected ${request.url}');
          }),
        );

        final queued = await service.queuePrompt(
          prompt: _sampleSdxlGraph(),
          clientId: 'cid-1',
        );
        expect(queued.promptId, 'pid-42');
        expect(queued.number, 7);

        await service.interrupt();
        await service.deleteFromQueue(const ['pid-42']);
        final bytes = await service.fetchViewImageBytes(
          const ComfyUiOutputImageRef(nodeId: '9', filename: 'out_001.png'),
        );
        expect(bytes, [9, 8, 7]);
        expect(calls, [
          'POST /prompt',
          'POST /interrupt',
          'POST /queue',
          'GET /view',
        ]);
      },
    );

    test('buildWebSocketUri 正确转换 http/https 为 ws/wss', () {
      final httpSvc = ComfyUiService(baseUrl: 'http://192.168.1.20:8188/');
      expect(
        httpSvc.buildWebSocketUri('abc').toString(),
        'ws://192.168.1.20:8188/ws?clientId=abc',
      );
      final httpsSvc = ComfyUiService(baseUrl: 'https://comfy.example.com/sub');
      expect(
        httpsSvc.buildWebSocketUri('xyz').toString(),
        'wss://comfy.example.com/sub/ws?clientId=xyz',
      );
    });

    test('parseWebSocketMessage 解析文本事件与类型 1 / 类型 4 二进制潜空间预览帧', () {
      final progress = ComfyUiService.parseWebSocketMessage(
        jsonEncode({
          'type': 'progress',
          'data': {'prompt_id': 'p1', 'node': '3', 'value': 14, 'max': 28},
        }),
      );
      expect(progress, isA<ComfyUiNodeProgressEvent>());
      final p = progress! as ComfyUiNodeProgressEvent;
      expect(p.nodeId, '3');
      expect(p.value, 14);
      expect(p.max, 28);

      final done = ComfyUiService.parseWebSocketMessage(
        jsonEncode({
          'type': 'executing',
          'data': {'prompt_id': 'p1', 'node': null},
        }),
      );
      expect(done, isA<ComfyUiNodeExecutingEvent>());
      expect((done! as ComfyUiNodeExecutingEvent).isCompleted, isTrue);

      final err = ComfyUiService.parseWebSocketMessage(
        jsonEncode({
          'type': 'execution_error',
          'data': {
            'prompt_id': 'p1',
            'node_id': '4',
            'node_type': 'CheckpointLoaderSimple',
            'exception_message': 'Model file not found',
          },
        }),
      );
      expect(err, isA<ComfyUiExecutionErrorEvent>());
      expect(
        (err! as ComfyUiExecutionErrorEvent).message,
        'Model file not found',
      );

      // 类型 1 二进制预览帧: [0,0,0,1] + [0,0,0,1] + jpeg payload
      final frame1 = Uint8List.fromList([
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0xFF,
        0xD8,
        0xFF,
      ]);
      final preview1 = ComfyUiService.parseWebSocketMessage(frame1);
      expect(preview1, isA<ComfyUiPreviewImageEvent>());
      expect((preview1! as ComfyUiPreviewImageEvent).imageBytes, [
        0xFF,
        0xD8,
        0xFF,
      ]);

      // 类型 4 带元数据预览帧: [0,0,0,4] + [0,0,0,2] + '{}' + png payload
      final frame4 = Uint8List.fromList([
        0,
        0,
        0,
        4,
        0,
        0,
        0,
        2,
        0x7B,
        0x7D,
        0x89,
        0x50,
        0x4E,
        0x47,
      ]);
      final preview4 = ComfyUiService.parseWebSocketMessage(frame4);
      expect(preview4, isA<ComfyUiPreviewImageEvent>());
      expect((preview4! as ComfyUiPreviewImageEvent).imageBytes, [
        0x89,
        0x50,
        0x4E,
        0x47,
      ]);
    });
  });

  group('ComfyUiWorkflowStore 持久化往返', () {
    test('保存并重新加载工作流模板、激活项、模型覆写与 LoRA 组合', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'comfy_store_test_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final store = ComfyUiWorkflowStore(
        directoryProvider: () async => tempDir,
      );
      expect((await store.load()).workflows, isEmpty);

      final preset = ComfyUiWorkflowPreset(
        id: 'wf_a',
        name: 'Illustrious Main',
        apiGraph: _sampleSdxlGraph(),
        nodeLayouts: ComfyUiWorkflowGraph.ensureCompleteLayouts(
          _sampleSdxlGraph(),
          const {},
        ),
        bindings: ComfyUiWorkflowGraph.detectBindings(_sampleSdxlGraph()),
        modelOverrides: const {'4::ckpt_name': 'custom.safetensors'},
        loras: const [
          ComfyUiLoraEntry(
            id: 'l1',
            name: 'anime.safetensors',
            strengthModel: 0.75,
            strengthClip: 0.5,
          ),
        ],
        createdAt: DateTime(2027, 1, 2),
        updatedAt: DateTime(2027, 1, 2),
      );
      final data = ComfyUiWorkflowStoreData(
        workflows: [preset],
        activeWorkflowId: 'wf_a',
        loraCombos: [
          ComfyUiLoraComboPreset(
            id: 'combo_1',
            name: 'Anime Style',
            loras: preset.loras,
            updatedAt: DateTime(2027, 1, 2),
          ),
        ],
      );

      await store.save(data);
      final reloaded = await store.load();
      expect(reloaded.activeWorkflowId, 'wf_a');
      expect(reloaded.workflows, hasLength(1));
      expect(reloaded.activeWorkflow?.name, 'Illustrious Main');
      expect(
        reloaded.activeWorkflow?.modelOverrides['4::ckpt_name'],
        'custom.safetensors',
      );
      expect(reloaded.activeWorkflow?.loras.first.strengthModel, 0.75);
      expect(reloaded.loraCombos, hasLength(1));
      expect(reloaded.loraCombos.first.name, 'Anime Style');
    });
  });
}
