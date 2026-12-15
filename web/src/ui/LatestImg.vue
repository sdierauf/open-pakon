<script setup lang="ts">
// An image that only loads the newest `src` asked for and keeps showing the
// last one until it is ready: quick clicks skip the renders in between and
// the picture never blanks. A `src` that fails is not asked for again
// until another one comes.
import { nextTick, onBeforeUnmount, ref, watch } from 'vue';

const props = defineProps<{ src: string; alt?: string }>();
const emit = defineEmits<{ shown: [] }>();
const shown = ref('');
let alive = true;
let loading = '';
let want = '';
let failed = '';
let retries = 0;
let retryTimer: ReturnType<typeof setTimeout> | null = null;

function clearRetry() {
  if (retryTimer) { clearTimeout(retryTimer); retryTimer = null; }
}
onBeforeUnmount(() => {
  alive = false;
  clearRetry();
});

function next() {
  if (!alive || loading || want === shown.value || want === failed) return;
  const s = (loading = want);
  const img = new Image();
  img.src = s;
  img.decode()
    .then(() => {
      if (!alive) return;
      failed = '';
      retries = 0;
      shown.value = s;
      nextTick(() => emit('shown'));
    })
    .catch(() => {
      if (!alive) return;
      failed = s;
      if (retries < 2) {
        retries++;
        clearRetry();
        retryTimer = setTimeout(() => {
          retryTimer = null;
          if (alive && want === s && failed === s) {
            failed = '';
            next();
          }
        }, retries * 1000);
      }
    })
    .finally(() => {
      loading = '';
      if (alive) next();
    });
}
watch(() => props.src, s => {
  clearRetry();
  failed = '';
  retries = 0;
  want = s;
  next();
}, { immediate: true });
</script>

<template>
  <img v-if="shown" :src="shown" :alt="alt ?? ''" draggable="false">
</template>
