import test from 'node:test';
import assert from 'node:assert/strict';
import { providerToolParameters, sanitizeProviderPayload } from '../src/provider_schema.mjs';

const aociUpdateEntryParameters = {
  type: 'object',
  additionalProperties: false,
  properties: {
    entries: {
      anyOf: [
        { type: 'null' },
        {
          type: 'array',
          items: {
            type: 'object',
            additionalProperties: false,
            required: ['new_entry'],
            oneOf: [
              {
                required: ['path'],
                not: { required: ['object_ref'] },
              },
              {
                required: ['object_ref'],
                not: { required: ['path'] },
              },
            ],
            properties: {
              new_entry: { type: 'string' },
              path: { type: 'string' },
              object_ref: { type: 'string' },
            },
          },
        },
      ],
    },
  },
};

test('providerToolParameters 移除严格编译器不支持的 not，且不修改原 schema', () => {
  const original = structuredClone(aociUpdateEntryParameters);
  const converted = providerToolParameters(aociUpdateEntryParameters);
  assert.deepEqual(aociUpdateEntryParameters, original);
  assert.equal(JSON.stringify(converted).includes('"not"'), false);
  assert.equal(converted.properties.entries.anyOf[1].items.oneOf[0].required[0], 'path');
  assert.equal(converted.properties.entries.anyOf[1].items.oneOf[1].required[0], 'object_ref');
});

test('sanitizeProviderPayload 处理顶层 tools、Responses 增量 tools 与 toolsAdded', () => {
  const payload = {
    model: 'fixture',
    input: [
      { role: 'user', content: [{ type: 'input_text', text: 'hi' }] },
      { type: 'additional_tools', role: 'developer', tools: [{ name: 'a', parameters: aociUpdateEntryParameters }] },
      { type: 'other', toolsAdded: [{ name: 'b', parameters: aociUpdateEntryParameters }] },
    ],
    tools: [{ type: 'function', name: 'c', parameters: aociUpdateEntryParameters }],
  };
  const original = structuredClone(payload);
  const converted = sanitizeProviderPayload(payload);
  assert.deepEqual(payload, original);
  assert.equal(JSON.stringify(converted).includes('"not"'), false);
  assert.deepEqual(converted.input[0], payload.input[0]);
  assert.equal(converted.tools[0].name, 'c');
});

test('sanitizeProviderPayload 处理 Chat Completions 的 tool.function.parameters', () => {
  const payload = {
    model: 'fixture',
    messages: [{ role: 'user', content: 'hi' }],
    tools: [{
      type: 'function',
      function: { name: 'lookup', description: '查询', parameters: aociUpdateEntryParameters },
    }],
  };
  const converted = sanitizeProviderPayload(payload);
  assert.equal(JSON.stringify(converted.tools[0].function.parameters).includes('"not"'), false);
  assert.equal(JSON.stringify(payload.tools[0].function.parameters).includes('"not"'), true);
});
