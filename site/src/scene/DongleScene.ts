import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import { STLLoader } from 'three/examples/jsm/loaders/STLLoader.js';

export type InspectMode = 'scroll' | 'assembled' | 'exploded' | 'xray';

export interface ProjectedCallout {
  id: 'esp32' | 'ledButtons' | 'coupler' | 'enclosure';
  x: number;
  y: number;
  visible: boolean;
}

// Exact millimeter geometry mirrored from case_model/case.scad
const DIM = {
  espW: 17.97,
  espL: 23.82,
  espPcbH: 1.45,
  espTotalH: 4.75,
  espUsbCenterH: 3.1,
  adapterW: 10.75,
  adapterL: 19.0,
  adapterH: 6.2,
  totalInternalL: 46.03,
  usbPlugW: 8.4,
  usbPlugH: 2.6,
  usbPlugL: 6.72,
  ledX: 0.87,
  ledYFromRear: 15.45,
  bootX: -4.09,
  bootYFromRear: 15.45,
  resetX: 4.82,
  resetYFromRear: 15.45,
  tol: 0.4,
  bottomWall: 2.2,
  topWall: 2.4,
  rearZone: 8.4,
  neckL: 4.0,
  capTip: 4.6,
  capPlugClearance: 1.2,
  adapterZClearance: 0.5,
};

const OUTER_L = DIM.rearZone + DIM.totalInternalL + DIM.tol; // 54.83
const ESP_Y0 = DIM.rearZone; // 8.40
const ESP_Y1 = ESP_Y0 + DIM.espL + DIM.tol; // 32.62
const ADAPTER_CUT_W = DIM.adapterW + DIM.tol; // 11.15
const OUTER_W = Math.max(DIM.espW + DIM.tol + 6.0, ADAPTER_CUT_W + 14.0); // 25.15
const NECK_Y0 = OUTER_L - DIM.neckL; // 50.83
const USB_CENTER_REL = Math.max(DIM.espUsbCenterH, DIM.adapterH / 2); // 3.10
const ESP_FLOOR_Z = DIM.bottomWall + (USB_CENTER_REL - DIM.espUsbCenterH); // 2.20
const ADAPTER_FLOOR_Z = DIM.bottomWall + (USB_CENTER_REL - DIM.adapterH / 2); // 2.20
const USB_CENTER_Z = DIM.bottomWall + USB_CENTER_REL; // 5.30
const ADAPTER_TOP_Z = ADAPTER_FLOOR_Z + DIM.adapterH + DIM.adapterZClearance; // 8.90
const TOTAL_H = ADAPTER_TOP_Z + DIM.topWall; // 11.30
const CAP_L = DIM.capTip + DIM.usbPlugL + DIM.capPlugClearance + DIM.neckL; // 16.52
const SCREW_X = (ADAPTER_CUT_W / 2 + (OUTER_W / 2 - 1.2 - 0.24)) / 2; // 8.355
const REAR_SCREW_Y = DIM.rearZone / 2; // 4.20
const FRONT_SCREW_Y = (ESP_Y1 + NECK_Y0) / 2; // 41.725

// Scale mm -> scene units for comfortable camera clipping & orbit distances
const SCALE = 0.085;

function roundedRectShape(w: number, h: number, r: number): THREE.Shape {
  const s = new THREE.Shape();
  const hw = w / 2;
  const hh = h / 2;
  const cr = Math.min(r, hw, hh);
  s.moveTo(-hw + cr, -hh);
  s.lineTo(hw - cr, -hh);
  s.quadraticCurveTo(hw, -hh, hw, -hh + cr);
  s.lineTo(hw, hh - cr);
  s.quadraticCurveTo(hw, hh, hw - cr, hh);
  s.lineTo(-hw + cr, hh);
  s.quadraticCurveTo(-hw, hh, -hw, hh - cr);
  s.lineTo(-hw, -hh + cr);
  s.quadraticCurveTo(-hw, -hh, -hw + cr, -hh);
  return s;
}

function makeChipTexture(): THREE.CanvasTexture {
  const canvas = document.createElement('canvas');
  canvas.width = 256;
  canvas.height = 256;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#1b1d22';
  ctx.fillRect(0, 0, 256, 256);

  // Subtle brushed IC finish
  ctx.fillStyle = 'rgba(255,255,255,0.03)';
  for (let i = 0; i < 40; i += 2) {
    ctx.fillRect(0, i * 6, 256, 1);
  }

  // Pin 1 dimple
  ctx.fillStyle = '#9ca3af';
  ctx.beginPath();
  ctx.arc(34, 34, 8, 0, Math.PI * 2);
  ctx.fill();

  // Silkscreen lettering
  ctx.fillStyle = '#d1d5db';
  ctx.textAlign = 'center';
  ctx.font = 'bold 28px monospace';
  ctx.fillText('ESP32-S3', 128, 108);
  ctx.font = '600 22px monospace';
  ctx.fillStyle = '#9ca3af';
  ctx.fillText('FH4R2', 128, 142);
  ctx.font = '500 16px monospace';
  ctx.fillStyle = '#6b7280';
  ctx.fillText('2.4GHz BLE/USB', 128, 178);

  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

function makePcbSilkscreenTexture(): THREE.CanvasTexture {
  const canvas = document.createElement('canvas');
  canvas.width = 360;
  canvas.height = 480;
  const ctx = canvas.getContext('2d')!;
  ctx.fillStyle = '#0e2d2c';
  ctx.fillRect(0, 0, 360, 480);

  // Subtle copper traces under soldermask
  ctx.strokeStyle = 'rgba(45, 212, 191, 0.16)';
  ctx.lineWidth = 3;
  for (let i = 0; i < 12; i++) {
    const x = 36 + i * 26;
    ctx.beginPath();
    ctx.moveTo(x, 0);
    ctx.lineTo(x, 120 + (i % 4) * 35);
    ctx.lineTo(180, 240);
    ctx.stroke();
  }
  ctx.strokeStyle = 'rgba(255,255,255,0.22)';
  ctx.lineWidth = 2;
  ctx.strokeRect(18, 18, 324, 444);

  ctx.fillStyle = 'rgba(255,255,255,0.75)';
  ctx.font = 'bold 20px monospace';
  ctx.textAlign = 'center';
  ctx.fillText('ESP32-S3-Zero', 180, 428);

  ctx.font = '600 14px monospace';
  ctx.fillStyle = 'rgba(255,255,255,0.65)';
  ctx.fillText('BOOT', 96, 198);
  ctx.fillText('RST', 274, 198);

  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

function smoothstep(edge0: number, edge1: number, x: number): number {
  const t = Math.max(0, Math.min(1, (x - edge0) / Math.max(0.0001, edge1 - edge0)));
  return t * t * (3 - 2 * t);
}

function makeSoftCircleTexture(size: number, power: number): THREE.CanvasTexture {
  const canvas = document.createElement('canvas');
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext('2d')!;
  const half = size / 2;
  const img = ctx.createImageData(size, size);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const dx = (x + 0.5 - half) / half;
      const dy = (y + 0.5 - half) / half;
      const r = Math.min(1, Math.hypot(dx, dy));
      const a = Math.pow(1 - r, power);
      const idx = (y * size + x) * 4;
      img.data[idx] = 255;
      img.data[idx + 1] = 255;
      img.data[idx + 2] = 255;
      img.data[idx + 3] = Math.round(a * 255);
    }
  }
  ctx.putImageData(img, 0, 0);
  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

function makeCadLabelTexture(text: string): THREE.CanvasTexture {
  const canvas = document.createElement('canvas');
  canvas.width = 256;
  canvas.height = 64;
  const ctx = canvas.getContext('2d')!;
  ctx.clearRect(0, 0, 256, 64);
  ctx.font = '600 30px "JetBrains Mono", ui-monospace, SFMono-Regular, monospace';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.lineWidth = 6;
  ctx.strokeStyle = 'rgba(9, 10, 13, 0.78)';
  ctx.strokeText(text, 128, 32);
  ctx.fillStyle = '#e2e8f0';
  ctx.fillText(text, 128, 32);
  const tex = new THREE.CanvasTexture(canvas);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

function buildDashedLinePositions(
  x0: number,
  y0: number,
  z0: number,
  x1: number,
  y1: number,
  z1: number,
  dashLen: number,
  gapLen: number,
): number[] {
  const dx = x1 - x0;
  const dy = y1 - y0;
  const dz = z1 - z0;
  const len = Math.hypot(dx, dy, dz);
  if (len <= 0.0001) return [];
  const ux = dx / len;
  const uy = dy / len;
  const uz = dz / len;
  const out: number[] = [];
  let s = 0;
  while (s < len) {
    const e = Math.min(len, s + dashLen);
    out.push(
      x0 + ux * s,
      y0 + uy * s,
      z0 + uz * s,
      x0 + ux * e,
      y0 + uy * e,
      z0 + uz * e,
    );
    s += dashLen + gapLen;
  }
  return out;
}

export class DongleScene {
  private readonly canvas: HTMLCanvasElement;
  private readonly renderer: THREE.WebGLRenderer;
  private readonly scene: THREE.Scene;
  private readonly camera: THREE.PerspectiveCamera;
  private readonly controls: OrbitControls;
  private readonly pmrem: THREE.PMREMGenerator;

  // Hierarchy: worldRoot -> assemblyRoot (OpenSCAD Z-up -> Three Y-up) -> centerRoot
  private readonly worldRoot = new THREE.Group();
  private readonly assemblyRoot = new THREE.Group();
  private readonly centerRoot = new THREE.Group();

  // Moving sub-assemblies
  private readonly bottomGroup = new THREE.Group();
  private readonly lidGroup = new THREE.Group();
  private readonly capGroup = new THREE.Group();
  private readonly espGroup = new THREE.Group();
  private readonly couplerGroup = new THREE.Group();
  private readonly screwsGroup = new THREE.Group();

  // Anchor points for SVG/DOM leader callouts (attached inside moving part groups)
  private readonly anchors: Record<ProjectedCallout['id'], THREE.Object3D> = {
    esp32: new THREE.Object3D(),
    ledButtons: new THREE.Object3D(),
    coupler: new THREE.Object3D(),
    enclosure: new THREE.Object3D(),
  };

  // Materials to animate dynamically
  private readonly lidMat: THREE.MeshStandardMaterial;
  private readonly depthPrepassMat = new THREE.MeshBasicMaterial({
    colorWrite: false,
    depthWrite: true,
    transparent: true,
    polygonOffset: true,
    polygonOffsetFactor: 0.5,
    polygonOffsetUnits: 1,
  });
  private bottomDepthPrepassMesh: THREE.Mesh | null = null;
  private lidDepthPrepassMesh: THREE.Mesh | null = null;
  private capDepthPrepassMesh: THREE.Mesh | null = null;
  private readonly bottomMat: THREE.MeshStandardMaterial;
  private readonly capMat: THREE.MeshStandardMaterial;
  private readonly ledMat: THREE.MeshStandardMaterial;
  private readonly ledLight: THREE.PointLight;
  private readonly rimLight: THREE.DirectionalLight;

  // Current & target animation states
  private inspectMode: InspectMode = 'scroll';
  private orbitEnabled = false;
  private dimmed = false;
  private scrollU = 0; // strictly clamped 0.0 .. 1.0 across the 5 chapters
  private curExplode = 0;
  private curCapSlide = 0;
  private curLidOpacity = 1;
  private curPos = new THREE.Vector3(1.5, 0, 0);
  private curRot = new THREE.Euler(0.42, -0.58, 0.14);
  private curScale = 1.0;
  private curLedColor = new THREE.Color(0x38bdf8);
  private targetLedColor = new THREE.Color(0x38bdf8);
  private manualLedOverride: THREE.Color | null = null;
  private curShellOpacity = 1.0;

  private rafId = 0;
  private clock = new THREE.Clock();
  private disposed = false;
  private onFrame?: (callouts: ProjectedCallout[], explodeAmount: number) => void;
  private tempVec = new THREE.Vector3();

  // Minimalist 3D environment & technical CAD overlays
  private readonly disposables: Array<{ dispose(): void }> = [];
  private readonly backdropGroup = new THREE.Group();
  private floorGlowMesh: THREE.Mesh | null = null;
  private floorGlowMat: THREE.MeshBasicMaterial | null = null;
  private dustPoints: THREE.Points | null = null;
  private readonly bleRingsGroup = new THREE.Group();
  private readonly bleRings: Array<{ line: THREE.LineLoop; mat: THREE.LineBasicMaterial }> = [];
  private readonly xrayRingGroup = new THREE.Group();
  private xrayOuterRing: THREE.LineSegments | null = null;
  private xrayInnerRing: THREE.LineSegments | null = null;
  private xrayOuterMat: THREE.LineBasicMaterial | null = null;
  private xrayInnerMat: THREE.LineBasicMaterial | null = null;
  private readonly guideLinesGroup = new THREE.Group();
  private screwAxesGroup: THREE.Group | null = null;
  private usbAxisLine: THREE.LineSegments | null = null;
  private guideLinesMat: THREE.LineBasicMaterial | null = null;
  private readonly cadDimsGroup = new THREE.Group();
  private cadLinesMat: THREE.LineBasicMaterial | null = null;
  private readonly cadLabelMats: THREE.SpriteMaterial[] = [];

  // Pointer parallax state
  private targetPointerX = 0;
  private targetPointerY = 0;
  private curPointerX = 0;
  private curPointerY = 0;
  private readonly camTargetPos = new THREE.Vector3(0, 1.35, 9.2);

  constructor(
    canvas: HTMLCanvasElement,
    onFrame?: (callouts: ProjectedCallout[], explodeAmount: number) => void,
  ) {
    this.canvas = canvas;
    this.onFrame = onFrame;

    this.renderer = new THREE.WebGLRenderer({
      canvas,
      antialias: true,
      alpha: true,
      powerPreference: 'high-performance',
    });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.toneMappingExposure = 1.18;
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;

    this.scene = new THREE.Scene();

    this.pmrem = new THREE.PMREMGenerator(this.renderer);
    const roomEnv = new RoomEnvironment();
    this.scene.environment = this.pmrem.fromScene(roomEnv, 0.04).texture;
    roomEnv.dispose();

    const width = window.innerWidth;
    const height = window.innerHeight;
    this.camera = new THREE.PerspectiveCamera(34, width / height, 0.1, 100);
    this.camera.position.set(0, 1.35, 9.2);

    this.controls = new OrbitControls(this.camera, canvas);
    this.controls.enableDamping = true;
    this.controls.dampingFactor = 0.06;
    this.controls.enablePan = false;
    this.controls.minDistance = 3.2;
    this.controls.maxDistance = 14.0;
    this.controls.enabled = false;

    // Studio lighting rig
    const ambient = new THREE.AmbientLight(0xdbeafe, 0.42);
    this.scene.add(ambient);

    const key = new THREE.DirectionalLight(0xffffff, 2.2);
    key.position.set(5, 8, 6);
    this.scene.add(key);

    this.rimLight = new THREE.DirectionalLight(0x38bdf8, 1.45);
    this.rimLight.position.set(-6, 3, -5);
    this.scene.add(this.rimLight);

    const fill = new THREE.DirectionalLight(0xa78bfa, 0.55);
    fill.position.set(3, -5, 4);
    this.scene.add(fill);

    // Enclosure PBR materials (matte carbon PETG/PLA look)
    this.bottomMat = new THREE.MeshStandardMaterial({
      color: 0x1a1c22,
      roughness: 0.62,
      metalness: 0.1,
      transparent: false,
      depthWrite: true,
      opacity: 1,
    });
    this.lidMat = new THREE.MeshStandardMaterial({
      color: 0x20232b,
      roughness: 0.55,
      metalness: 0.14,
      transparent: false,
      depthWrite: true,
      opacity: 1,
    });
    this.capMat = new THREE.MeshStandardMaterial({
      color: 0x262a34,
      roughness: 0.52,
      metalness: 0.16,
      transparent: false,
      depthWrite: true,
      opacity: 1,
    });

    // WS2812 RGB LED emitter
    this.ledMat = new THREE.MeshStandardMaterial({
      color: 0x38bdf8,
      emissive: 0x38bdf8,
      emissiveIntensity: 3.4,
      roughness: 0.2,
      metalness: 0.0,
    });
    this.ledLight = new THREE.PointLight(0x38bdf8, 1.9, 6.0, 1.8);

    // Coordinate transform: OpenSCAD (X right, Y forward, Z up) -> Three.js Y-up
    this.assemblyRoot.rotation.x = -Math.PI / 2;
    this.assemblyRoot.scale.setScalar(SCALE);
    this.centerRoot.position.set(0, -OUTER_L / 2 - 2.0, -TOTAL_H / 2);

    this.centerRoot.add(
      this.bottomGroup,
      this.lidGroup,
      this.capGroup,
      this.espGroup,
      this.couplerGroup,
      this.screwsGroup,
    );
    this.assemblyRoot.add(this.centerRoot);
    this.worldRoot.add(this.assemblyRoot);
    this.scene.add(this.worldRoot);

    this.buildProceduralHardware();
    this.buildEnvironmentElements();
    this.loadEnclosureStls();
    this.handleResize();

    window.addEventListener('resize', this.handleResize);
    window.addEventListener('pointermove', this.handlePointerMove, { passive: true });
    document.addEventListener('mouseleave', this.handlePointerLeave);
    this.clock.start();
    this.tick();
  }

  private buildProceduralHardware(): void {
    const steelMat = new THREE.MeshStandardMaterial({
      color: 0xd4d8e0,
      metalness: 0.92,
      roughness: 0.24,
    });
    const darkMetalMat = new THREE.MeshStandardMaterial({
      color: 0x2a2e38,
      metalness: 0.82,
      roughness: 0.34,
    });
    const goldMat = new THREE.MeshStandardMaterial({
      color: 0xd9a841,
      metalness: 0.94,
      roughness: 0.26,
    });
    const pcbSideMat = new THREE.MeshStandardMaterial({
      color: 0x0b2423,
      roughness: 0.72,
      metalness: 0.08,
    });
    const pcbTopMat = new THREE.MeshStandardMaterial({
      map: makePcbSilkscreenTexture(),
      roughness: 0.48,
      metalness: 0.12,
    });

    // ── Waveshare ESP32-S3-Zero ──
    const espYCenter = ESP_Y0 + DIM.espL / 2;
    const pcbGeo = new THREE.BoxGeometry(DIM.espW, DIM.espL, DIM.espPcbH);
    const pcbMesh = new THREE.Mesh(pcbGeo, [
      pcbSideMat,
      pcbSideMat,
      pcbSideMat,
      pcbSideMat,
      pcbTopMat, // +Z top face
      pcbSideMat,
    ]);
    pcbMesh.position.set(0, espYCenter, ESP_FLOOR_Z + DIM.espPcbH / 2);
    this.espGroup.add(pcbMesh);

    // Gold castellated pads along left & right edges
    const padGeo = new THREE.CylinderGeometry(0.42, 0.42, DIM.espPcbH + 0.08, 12);
    padGeo.rotateX(Math.PI / 2);
    for (let i = 0; i < 8; i++) {
      const py = ESP_Y0 + 2.2 + i * 2.54;
      for (const sx of [-1, 1]) {
        const pad = new THREE.Mesh(padGeo, goldMat);
        pad.position.set(sx * (DIM.espW / 2 - 0.18), py, ESP_FLOOR_Z + DIM.espPcbH / 2);
        this.espGroup.add(pad);
      }
    }
    // 5 rear pads
    for (let i = -2; i <= 2; i++) {
      const pad = new THREE.Mesh(padGeo, goldMat);
      pad.position.set(i * 2.54, ESP_Y0 + 0.18, ESP_FLOOR_Z + DIM.espPcbH / 2);
      this.espGroup.add(pad);
    }

    // Main ESP32-S3 QFN-56 IC
    const chipMat = new THREE.MeshStandardMaterial({
      map: makeChipTexture(),
      roughness: 0.45,
      metalness: 0.15,
    });
    const chipBodyMat = new THREE.MeshStandardMaterial({
      color: 0x16181c,
      roughness: 0.5,
      metalness: 0.12,
    });
    const chipMesh = new THREE.Mesh(new THREE.BoxGeometry(7.0, 7.0, 0.9), [
      chipBodyMat,
      chipBodyMat,
      chipBodyMat,
      chipBodyMat,
      chipMat,
      chipBodyMat,
    ]);
    chipMesh.position.set(0, ESP_Y0 + 8.9, ESP_FLOOR_Z + DIM.espPcbH + 0.45);
    this.espGroup.add(chipMesh);

    // Ceramic 2.4 GHz BLE/Wi-Fi antenna at rear
    const antMat = new THREE.MeshStandardMaterial({
      color: 0xefeae0,
      roughness: 0.35,
      metalness: 0.06,
    });
    const ant = new THREE.Mesh(new THREE.BoxGeometry(5.2, 3.0, 1.4), antMat);
    ant.position.set(0, ESP_Y0 + 2.3, ESP_FLOOR_Z + DIM.espPcbH + 0.7);
    this.espGroup.add(ant);

    // Crystal oscillator + SMD decoupling caps
    const xtal = new THREE.Mesh(new THREE.BoxGeometry(2.0, 1.6, 0.55), steelMat);
    xtal.position.set(-5.4, ESP_Y0 + 8.2, ESP_FLOOR_Z + DIM.espPcbH + 0.28);
    this.espGroup.add(xtal);

    const smdMat = new THREE.MeshStandardMaterial({
      color: 0x8b6a48,
      roughness: 0.45,
      metalness: 0.25,
    });
    for (let i = 0; i < 6; i++) {
      const cap = new THREE.Mesh(new THREE.BoxGeometry(1.1, 0.65, 0.5), smdMat);
      cap.position.set(-5.2 + i * 2.1, ESP_Y0 + 13.6, ESP_FLOOR_Z + DIM.espPcbH + 0.25);
      this.espGroup.add(cap);
    }

    // Female USB-C receptacle on ESP32-S3-Zero front edge
    const usbFShape = roundedRectShape(8.94, 3.22, 1.15);
    const usbFGeo = new THREE.ExtrudeGeometry(usbFShape, {
      depth: 7.35,
      bevelEnabled: true,
      bevelSize: 0.12,
      bevelThickness: 0.12,
      bevelSegments: 2,
    });
    const usbFMesh = new THREE.Mesh(usbFGeo, steelMat);
    usbFMesh.rotation.x = Math.PI / 2;
    usbFMesh.position.set(0, ESP_Y0 + DIM.espL + 0.5, USB_CENTER_Z);
    this.espGroup.add(usbFMesh);

    // WS2812 RGB LED (exact caliper coordinate)
    const ledBase = new THREE.Mesh(
      new THREE.BoxGeometry(2.0, 2.0, 0.6),
      new THREE.MeshStandardMaterial({ color: 0xe5e7eb, roughness: 0.35 }),
    );
    ledBase.position.set(
      DIM.ledX,
      ESP_Y0 + DIM.ledYFromRear,
      ESP_FLOOR_Z + DIM.espPcbH + 0.3,
    );
    this.espGroup.add(ledBase);

    const ledLens = new THREE.Mesh(new THREE.CylinderGeometry(0.68, 0.68, 0.35, 16), this.ledMat);
    ledLens.rotation.x = Math.PI / 2;
    ledLens.position.set(
      DIM.ledX,
      ESP_Y0 + DIM.ledYFromRear,
      ESP_FLOOR_Z + DIM.espPcbH + 0.72,
    );
    this.espGroup.add(ledLens);

    this.ledLight.position.set(
      DIM.ledX,
      ESP_Y0 + DIM.ledYFromRear,
      ESP_FLOOR_Z + DIM.espPcbH + 2.8,
    );
    this.espGroup.add(this.ledLight);

    // BOOT & RST micro tactile switches
    const btnBodyGeo = new THREE.BoxGeometry(2.8, 2.0, 0.85);
    const btnCapGeo = new THREE.CylinderGeometry(0.75, 0.75, 0.6, 16);
    btnCapGeo.rotateX(Math.PI / 2);
    const btnCapMat = new THREE.MeshStandardMaterial({ color: 0x111827, roughness: 0.5 });

    for (const bx of [DIM.bootX, DIM.resetX]) {
      const body = new THREE.Mesh(btnBodyGeo, steelMat);
      body.position.set(bx, ESP_Y0 + DIM.bootYFromRear, ESP_FLOOR_Z + DIM.espPcbH + 0.42);
      this.espGroup.add(body);
      const plunger = new THREE.Mesh(btnCapGeo, btnCapMat);
      plunger.position.set(bx, ESP_Y0 + DIM.bootYFromRear, ESP_FLOOR_Z + DIM.espPcbH + 1.0);
      this.espGroup.add(plunger);
    }

    // Callout anchors positioned for non-crossing quadrant leader lines
    this.anchors.esp32.position.set(0.0, ESP_Y0 + 7.5, ESP_FLOOR_Z + DIM.espPcbH + 1.0);
    this.espGroup.add(this.anchors.esp32);

    this.anchors.ledButtons.position.set(
      DIM.resetX,
      ESP_Y0 + DIM.ledYFromRear,
      ESP_FLOOR_Z + DIM.espPcbH + 1.3,
    );
    this.espGroup.add(this.anchors.ledButtons);

    // ── DLTech010 USB-C Male-to-Male Coupler ──
    const couplerBodyShape = roundedRectShape(DIM.adapterW, DIM.adapterH, 2.2);
    const couplerBodyGeo = new THREE.ExtrudeGeometry(couplerBodyShape, {
      depth: DIM.adapterL,
      bevelEnabled: true,
      bevelSize: 0.3,
      bevelThickness: 0.35,
      bevelSegments: 3,
    });
    const couplerBody = new THREE.Mesh(couplerBodyGeo, darkMetalMat);
    couplerBody.rotation.x = Math.PI / 2;
    couplerBody.position.set(0, OUTER_L - 0.15, USB_CENTER_Z);
    this.couplerGroup.add(couplerBody);

    // Subtle anodized grip bands
    const bandMat = new THREE.MeshStandardMaterial({
      color: 0x3b4252,
      metalness: 0.88,
      roughness: 0.25,
    });
    for (const off of [-4.0, 0, 4.0]) {
      const bandShape = roundedRectShape(DIM.adapterW + 0.18, DIM.adapterH + 0.18, 2.25);
      const bandGeo = new THREE.ExtrudeGeometry(bandShape, {
        depth: 0.7,
        bevelEnabled: false,
      });
      const band = new THREE.Mesh(bandGeo, bandMat);
      band.rotation.x = Math.PI / 2;
      band.position.set(0, OUTER_L - DIM.adapterL / 2 + off, USB_CENTER_Z);
      this.couplerGroup.add(band);
    }

    // Front & rear exposed USB-C male plugs
    const plugShape = roundedRectShape(DIM.usbPlugW, DIM.usbPlugH, 1.25);
    const plugGeo = new THREE.ExtrudeGeometry(plugShape, {
      depth: DIM.usbPlugL,
      bevelEnabled: true,
      bevelSize: 0.08,
      bevelThickness: 0.08,
      bevelSegments: 2,
    });
    const frontPlug = new THREE.Mesh(plugGeo, steelMat);
    frontPlug.rotation.x = Math.PI / 2;
    frontPlug.position.set(0, OUTER_L + DIM.usbPlugL, USB_CENTER_Z);
    this.couplerGroup.add(frontPlug);

    const rearPlug = new THREE.Mesh(plugGeo, steelMat);
    rearPlug.rotation.x = Math.PI / 2;
    rearPlug.position.set(0, OUTER_L - DIM.adapterL, USB_CENTER_Z);
    this.couplerGroup.add(rearPlug);

    // Dark interior USB-C tongue hint on front tip
    const tongueMat = new THREE.MeshStandardMaterial({ color: 0x111827, roughness: 0.4 });
    const tongue = new THREE.Mesh(new THREE.BoxGeometry(6.6, 0.4, 0.7), tongueMat);
    tongue.position.set(0, OUTER_L + DIM.usbPlugL - 0.15, USB_CENTER_Z);
    this.couplerGroup.add(tongue);

    this.anchors.coupler.position.set(0, OUTER_L - 7.0, USB_CENTER_Z + 2.2);
    this.couplerGroup.add(this.anchors.coupler);

    // ── 4x M2 Stainless Hex-Socket Screws ──
    const screwHeadGeo = new THREE.CylinderGeometry(1.85, 1.85, 1.6, 16);
    screwHeadGeo.rotateX(Math.PI / 2);
    const screwShaftGeo = new THREE.CylinderGeometry(0.95, 0.95, 6.5, 12);
    screwShaftGeo.rotateX(Math.PI / 2);
    const socketGeo = new THREE.CylinderGeometry(0.8, 0.8, 0.7, 6);
    socketGeo.rotateX(Math.PI / 2);

    const screwCoords: [number, number][] = [
      [-SCREW_X, REAR_SCREW_Y],
      [SCREW_X, REAR_SCREW_Y],
      [-SCREW_X, FRONT_SCREW_Y],
      [SCREW_X, FRONT_SCREW_Y],
    ];
    for (const [sx, sy] of screwCoords) {
      const s = new THREE.Group();
      const head = new THREE.Mesh(screwHeadGeo, steelMat);
      head.position.z = TOTAL_H - 0.7;
      const shaft = new THREE.Mesh(screwShaftGeo, steelMat);
      shaft.position.z = TOTAL_H - 4.4;
      const socket = new THREE.Mesh(
        socketGeo,
        new THREE.MeshStandardMaterial({ color: 0x111827, roughness: 0.6 }),
      );
      socket.position.z = TOTAL_H - 0.15;
      s.add(head, shaft, socket);
      s.position.set(sx, sy, 0);
      this.screwsGroup.add(s);
    }

    // Anchor on lifted top-left shell edge (zero crossing with bottom-left PCB anchor)
    this.anchors.enclosure.position.set(-OUTER_W * 0.4, OUTER_L * 0.28, TOTAL_H - 1.2);
    this.lidGroup.add(this.anchors.enclosure);

    // Explicit draw order so translucent X-Ray lid always composites cleanly after opaque internals
    this.espGroup.traverse((o) => {
      if (o instanceof THREE.Mesh) o.renderOrder = 2;
    });
    this.couplerGroup.traverse((o) => {
      if (o instanceof THREE.Mesh) o.renderOrder = 2;
    });
    this.screwsGroup.traverse((o) => {
      if (o instanceof THREE.Mesh) o.renderOrder = 3;
    });
  }

  private buildEnvironmentElements(): void {
    const dotTex = makeSoftCircleTexture(32, 2.2);
    const glowTex = makeSoftCircleTexture(256, 3.0);
    this.disposables.push(dotTex, glowTex);

    // ── 1. Perspective CAD Dot Grid & Registration Crosshairs ──
    this.backdropGroup.position.set(0, -2.35, -0.8);
    const gridCount = 41;
    const halfGrid = Math.floor(gridCount / 2);
    const spacing = 0.65;
    const maxR = 12.8;
    const dotPositions: number[] = [];
    const dotColors: number[] = [];
    const crossPositions: number[] = [];
    const crossColors: number[] = [];

    for (let iz = -halfGrid; iz <= halfGrid; iz++) {
      for (let ix = -halfGrid; ix <= halfGrid; ix++) {
        const x = ix * spacing;
        const z = iz * spacing;
        const r = Math.hypot(x, z);
        if (r >= maxR) continue;
        const fade = Math.pow(1 - r / maxR, 1.8);
        dotPositions.push(x, 0, z);
        dotColors.push(0.58 * fade, 0.72 * fade, 0.88 * fade);

        if (ix % 5 === 0 && iz % 5 === 0) {
          const arm = 0.11;
          const cr = 0.7 * fade;
          const cg = 0.84 * fade;
          const cb = 1.0 * fade;
          crossPositions.push(x - arm, 0.005, z, x + arm, 0.005, z);
          crossColors.push(cr, cg, cb, cr, cg, cb);
          crossPositions.push(x, 0.005, z - arm, x, 0.005, z + arm);
          crossColors.push(cr, cg, cb, cr, cg, cb);
        }
      }
    }

    const dotGeo = new THREE.BufferGeometry();
    dotGeo.setAttribute('position', new THREE.Float32BufferAttribute(dotPositions, 3));
    dotGeo.setAttribute('color', new THREE.Float32BufferAttribute(dotColors, 3));
    const dotMat = new THREE.PointsMaterial({
      size: 0.085,
      map: dotTex,
      vertexColors: true,
      transparent: true,
      opacity: 0.62,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      sizeAttenuation: true,
    });
    const dotPoints = new THREE.Points(dotGeo, dotMat);
    dotPoints.renderOrder = 0;
    this.backdropGroup.add(dotPoints);
    this.disposables.push(dotGeo, dotMat);

    const crossGeo = new THREE.BufferGeometry();
    crossGeo.setAttribute('position', new THREE.Float32BufferAttribute(crossPositions, 3));
    crossGeo.setAttribute('color', new THREE.Float32BufferAttribute(crossColors, 3));
    const crossMat = new THREE.LineBasicMaterial({
      vertexColors: true,
      transparent: true,
      opacity: 0.22,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    const crossLines = new THREE.LineSegments(crossGeo, crossMat);
    crossLines.renderOrder = 0;
    this.backdropGroup.add(crossLines);
    this.disposables.push(crossGeo, crossMat);

    // ── 3a. Soft Ambient Floor Glow Anchored Under Dongle ──
    const glowGeo = new THREE.PlaneGeometry(9.5, 9.5);
    glowGeo.rotateX(-Math.PI / 2);
    this.floorGlowMat = new THREE.MeshBasicMaterial({
      map: glowTex,
      color: 0x38bdf8,
      transparent: true,
      opacity: 0.22,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    this.floorGlowMesh = new THREE.Mesh(glowGeo, this.floorGlowMat);
    this.floorGlowMesh.position.set(0, 0.02, 0);
    this.floorGlowMesh.renderOrder = 0;
    this.backdropGroup.add(this.floorGlowMesh);
    this.disposables.push(glowGeo, this.floorGlowMat);

    this.scene.add(this.backdropGroup);

    // ── 3b. Subtle Depth Micro-Particles (Deterministic Seed) ──
    const particleCount = 56;
    const pPos = new Float32Array(particleCount * 3);
    let seed = 0x51a7c3d9;
    const nextRand = (): number => {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      return seed / 0xffffffff;
    };
    for (let i = 0; i < particleCount; i++) {
      pPos[i * 3] = (nextRand() * 2 - 1) * 8.5;
      pPos[i * 3 + 1] = (nextRand() * 2 - 1) * 4.2;
      pPos[i * 3 + 2] = -6.5 + nextRand() * 9.3;
    }
    const dustGeo = new THREE.BufferGeometry();
    dustGeo.setAttribute('position', new THREE.BufferAttribute(pPos, 3));
    const dustMat = new THREE.PointsMaterial({
      size: 0.065,
      map: dotTex,
      color: 0xcbd5e1,
      transparent: true,
      opacity: 0.28,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
      sizeAttenuation: true,
    });
    this.dustPoints = new THREE.Points(dustGeo, dustMat);
    this.dustPoints.renderOrder = 0;
    this.scene.add(this.dustPoints);
    this.disposables.push(dustGeo, dustMat);

    // ── 2a. Concentric BLE Pulse Rings (Hero / Wireless HID) ──
    const ringSegs = 96;
    const ringVerts: number[] = [];
    for (let i = 0; i < ringSegs; i++) {
      const a = (i / ringSegs) * Math.PI * 2;
      ringVerts.push(Math.cos(a), Math.sin(a), 0);
    }
    const bleGeo = new THREE.BufferGeometry();
    bleGeo.setAttribute('position', new THREE.Float32BufferAttribute(ringVerts, 3));
    this.disposables.push(bleGeo);

    this.bleRingsGroup.rotation.x = Math.PI / 2;
    this.bleRingsGroup.position.set(0, 0.03, 0);
    for (let i = 0; i < 3; i++) {
      const mat = new THREE.LineBasicMaterial({
        color: 0x38bdf8,
        transparent: true,
        opacity: 0,
        blending: THREE.AdditiveBlending,
        depthWrite: false,
      });
      const line = new THREE.LineLoop(bleGeo, mat);
      line.renderOrder = 0;
      this.bleRingsGroup.add(line);
      this.bleRings.push({ line, mat });
      this.disposables.push(mat);
    }
    this.backdropGroup.add(this.bleRingsGroup);

    // ── 2b. Security / X-Ray Segmented Chip Ring ──
    this.xrayRingGroup.position.set(0, (ESP_Y0 + ESP_Y1) / 2, ESP_FLOOR_Z + 2.6);
    this.xrayRingGroup.visible = false;

    const outerSegs = 24;
    const outerR = 13.5;
    const outerPos: number[] = [];
    for (let i = 0; i < outerSegs; i++) {
      const a0 = (i / outerSegs) * Math.PI * 2;
      const a1 = a0 + ((Math.PI * 2) / outerSegs) * 0.58;
      outerPos.push(
        Math.cos(a0) * outerR,
        Math.sin(a0) * outerR,
        0,
        Math.cos(a1) * outerR,
        Math.sin(a1) * outerR,
        0,
      );
    }
    const xrayOuterGeo = new THREE.BufferGeometry();
    xrayOuterGeo.setAttribute('position', new THREE.Float32BufferAttribute(outerPos, 3));
    this.xrayOuterMat = new THREE.LineBasicMaterial({
      color: 0xa78bfa,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    this.xrayOuterRing = new THREE.LineSegments(xrayOuterGeo, this.xrayOuterMat);
    this.xrayOuterRing.renderOrder = 4;

    const innerR = 10.2;
    const innerPos: number[] = [];
    for (let q = 0; q < 4; q++) {
      const base = q * (Math.PI / 2) + 0.25;
      const span = Math.PI / 2 - 0.5;
      const subSteps = 8;
      for (let s = 0; s < subSteps; s++) {
        const a0 = base + (s / subSteps) * span;
        const a1 = base + ((s + 1) / subSteps) * span;
        innerPos.push(
          Math.cos(a0) * innerR,
          Math.sin(a0) * innerR,
          0,
          Math.cos(a1) * innerR,
          Math.sin(a1) * innerR,
          0,
        );
      }
      // Cardinal tick
      const ca = q * (Math.PI / 2);
      innerPos.push(
        Math.cos(ca) * 8.9,
        Math.sin(ca) * 8.9,
        0,
        Math.cos(ca) * 11.5,
        Math.sin(ca) * 11.5,
        0,
      );
    }
    const xrayInnerGeo = new THREE.BufferGeometry();
    xrayInnerGeo.setAttribute('position', new THREE.Float32BufferAttribute(innerPos, 3));
    this.xrayInnerMat = new THREE.LineBasicMaterial({
      color: 0xa78bfa,
      transparent: true,
      opacity: 0,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    this.xrayInnerRing = new THREE.LineSegments(xrayInnerGeo, this.xrayInnerMat);
    this.xrayInnerRing.renderOrder = 4;

    this.xrayRingGroup.add(this.xrayOuterRing, this.xrayInnerRing);
    this.centerRoot.add(this.xrayRingGroup);
    this.disposables.push(xrayOuterGeo, xrayInnerGeo, this.xrayOuterMat, this.xrayInnerMat);

    // ── 2c. Exploded View Assembly Guide Axes ──
    this.guideLinesMat = new THREE.LineBasicMaterial({
      color: 0x7dd3fc,
      transparent: true,
      opacity: 0,
      depthWrite: false,
    });
    this.disposables.push(this.guideLinesMat);

    const screwAxisPos: number[] = [];
    const screwCoords: [number, number][] = [
      [-SCREW_X, REAR_SCREW_Y],
      [SCREW_X, REAR_SCREW_Y],
      [-SCREW_X, FRONT_SCREW_Y],
      [SCREW_X, FRONT_SCREW_Y],
    ];
    for (const [sx, sy] of screwCoords) {
      screwAxisPos.push(...buildDashedLinePositions(sx, sy, 0, sx, sy, 1, 0.06, 0.045));
    }
    const screwAxisGeo = new THREE.BufferGeometry();
    screwAxisGeo.setAttribute('position', new THREE.Float32BufferAttribute(screwAxisPos, 3));
    const screwAxisLines = new THREE.LineSegments(screwAxisGeo, this.guideLinesMat);
    screwAxisLines.renderOrder = 4;
    this.screwAxesGroup = new THREE.Group();
    this.screwAxesGroup.position.set(0, 0, 2.0);
    this.screwAxesGroup.add(screwAxisLines);
    this.disposables.push(screwAxisGeo);

    const usbAxisPos = buildDashedLinePositions(0, 0, 0, 0, 1, 0, 0.06, 0.045);
    const usbAxisGeo = new THREE.BufferGeometry();
    usbAxisGeo.setAttribute('position', new THREE.Float32BufferAttribute(usbAxisPos, 3));
    this.usbAxisLine = new THREE.LineSegments(usbAxisGeo, this.guideLinesMat);
    this.usbAxisLine.position.set(0, ESP_Y1, USB_CENTER_Z);
    this.usbAxisLine.renderOrder = 4;
    this.disposables.push(usbAxisGeo);

    this.guideLinesGroup.add(this.screwAxesGroup, this.usbAxisLine);
    this.guideLinesGroup.visible = false;
    this.centerRoot.add(this.guideLinesGroup);

    // ── 5. Technical CAD Dimension Bars & Labels (Exploded View) ──
    const hw = OUTER_W / 2;
    const dimPos: number[] = [];
    const pushSeg = (x0: number, y0: number, z0: number, x1: number, y1: number, z1: number) => {
      dimPos.push(x0, y0, z0, x1, y1, z1);
    };

    // Length bar (right side)
    const lx = hw + 5.8;
    pushSeg(lx, 0, 0, lx, OUTER_L, 0);
    pushSeg(lx - 1.8, 0, 0, lx + 1.8, 0, 0);
    pushSeg(lx - 1.8, OUTER_L, 0, lx + 1.8, OUTER_L, 0);
    pushSeg(hw + 1.5, 0, 0, lx, 0, 0);
    pushSeg(hw + 1.5, OUTER_L, 0, lx, OUTER_L, 0);

    // Width bar (rear side)
    const wy = -6.2;
    pushSeg(-hw, wy, 0, hw, wy, 0);
    pushSeg(-hw, wy - 1.8, 0, -hw, wy + 1.8, 0);
    pushSeg(hw, wy - 1.8, 0, hw, wy + 1.8, 0);
    pushSeg(-hw, -1.5, 0, -hw, wy, 0);
    pushSeg(hw, -1.5, 0, hw, wy, 0);

    // Height bar (rear-left vertical corner)
    const hx = -hw - 5.8;
    pushSeg(hx, 0, 0, hx, 0, TOTAL_H);
    pushSeg(hx - 1.8, 0, 0, hx + 1.8, 0, 0);
    pushSeg(hx - 1.8, 0, TOTAL_H, hx + 1.8, 0, TOTAL_H);
    pushSeg(-hw - 1.5, 0, 0, hx, 0, 0);
    pushSeg(-hw - 1.5, 0, TOTAL_H, hx, 0, TOTAL_H);

    // 4 L-shaped footprint corner brackets
    const bx = hw + 2.2;
    const by0 = -2.2;
    const by1 = OUTER_L + 2.2;
    const bz = -0.3;
    const leg = 3.2;
    pushSeg(-bx, by0, bz, -bx + leg, by0, bz);
    pushSeg(-bx, by0, bz, -bx, by0 + leg, bz);
    pushSeg(bx, by0, bz, bx - leg, by0, bz);
    pushSeg(bx, by0, bz, bx, by0 + leg, bz);
    pushSeg(-bx, by1, bz, -bx + leg, by1, bz);
    pushSeg(-bx, by1, bz, -bx, by1 - leg, bz);
    pushSeg(bx, by1, bz, bx - leg, by1, bz);
    pushSeg(bx, by1, bz, bx, by1 - leg, bz);

    const cadGeo = new THREE.BufferGeometry();
    cadGeo.setAttribute('position', new THREE.Float32BufferAttribute(dimPos, 3));
    this.cadLinesMat = new THREE.LineBasicMaterial({
      color: 0x94a3b8,
      transparent: true,
      opacity: 0,
      depthWrite: false,
    });
    const cadLines = new THREE.LineSegments(cadGeo, this.cadLinesMat);
    cadLines.renderOrder = 4;
    this.cadDimsGroup.add(cadLines);
    this.disposables.push(cadGeo, this.cadLinesMat);

    const addCadLabel = (text: string, x: number, y: number, z: number) => {
      const tex = makeCadLabelTexture(text);
      const mat = new THREE.SpriteMaterial({
        map: tex,
        transparent: true,
        opacity: 0,
        depthWrite: false,
      });
      const sprite = new THREE.Sprite(mat);
      sprite.position.set(x, y, z);
      sprite.scale.set(13.5, 3.4, 1);
      sprite.renderOrder = 5;
      this.cadDimsGroup.add(sprite);
      this.cadLabelMats.push(mat);
      this.disposables.push(tex, mat);
    };
    addCadLabel(`${OUTER_L.toFixed(1)} mm`, lx + 6.4, OUTER_L / 2, 0);
    addCadLabel(`${OUTER_W.toFixed(1)} mm`, 0, wy - 3.6, 0);
    addCadLabel(`${TOTAL_H.toFixed(1)} mm`, hx - 6.4, 0, TOTAL_H / 2);

    this.cadDimsGroup.visible = false;
    this.centerRoot.add(this.cadDimsGroup);
  }

  private loadEnclosureStls(): void {
    const loader = new STLLoader();

    loader.load('/models/case-bottom.stl', (geo) => {
      geo.computeVertexNormals();
      const depthMesh = new THREE.Mesh(geo, this.depthPrepassMat);
      depthMesh.renderOrder = 7;
      depthMesh.visible = false;
      this.bottomGroup.add(depthMesh);
      this.bottomDepthPrepassMesh = depthMesh;

      const mesh = new THREE.Mesh(geo, this.bottomMat);
      mesh.renderOrder = 8;
      this.bottomGroup.add(mesh);
    });

    loader.load('/models/case-lid.stl', (geo) => {
      geo.computeVertexNormals();
      // Depth-only pre-pass rendered before the visible translucent lid so internal
      // ribs, screw bosses and back faces are depth-culled instead of double-blending.
      const depthMesh = new THREE.Mesh(geo, this.depthPrepassMat);
      depthMesh.rotation.y = Math.PI;
      depthMesh.position.z = TOTAL_H;
      depthMesh.renderOrder = 9;
      depthMesh.visible = false;
      this.lidGroup.add(depthMesh);
      this.lidDepthPrepassMesh = depthMesh;

      const mesh = new THREE.Mesh(geo, this.lidMat);
      // Undo case.scad print orientation: rotate([0, 180, 0]) translated to z = total_h
      mesh.rotation.y = Math.PI;
      mesh.position.z = TOTAL_H;
      mesh.renderOrder = 10;
      this.lidGroup.add(mesh);
    });

    loader.load('/models/case-cap.stl', (geo) => {
      geo.computeVertexNormals();
      const depthMesh = new THREE.Mesh(geo, this.depthPrepassMat);
      depthMesh.rotation.x = Math.PI / 2;
      depthMesh.position.set(0, NECK_Y0 + CAP_L, TOTAL_H / 2);
      depthMesh.renderOrder = 11;
      depthMesh.visible = false;
      this.capGroup.add(depthMesh);
      this.capDepthPrepassMesh = depthMesh;

      const mesh = new THREE.Mesh(geo, this.capMat);
      // Exact assembled cap pose from case.scad lines 412-414
      mesh.rotation.x = Math.PI / 2;
      mesh.position.set(0, NECK_Y0 + CAP_L, TOTAL_H / 2);
      mesh.renderOrder = 12;
      this.capGroup.add(mesh);
    });
  }

  public setScrollTimeline(u: number): void {
    this.scrollU = Math.max(0, Math.min(1, Number.isFinite(u) ? u : 0));
  }

  public setInspectMode(mode: InspectMode): void {
    this.inspectMode = mode;
  }

  public setOrbitEnabled(enabled: boolean): void {
    this.orbitEnabled = enabled;
    this.controls.enabled = enabled;
    this.canvas.style.pointerEvents = enabled ? 'auto' : 'none';
    if (enabled) {
      this.controls.target.copy(this.worldRoot.position);
      this.controls.update();
    } else {
      this.camera.position.lerp(new THREE.Vector3(0, 1.35, 9.2), 0.35);
      this.camera.lookAt(0, 0, 0);
    }
  }

  public setLedColor(hex: number | null): void {
    this.manualLedOverride = hex !== null ? new THREE.Color(hex) : null;
  }

  public setDimmed(dimmed: boolean): void {
    this.dimmed = dimmed;
    this.canvas.classList.toggle('is-dimmed', dimmed);
  }

  private getTargetPose(): {
    pos: THREE.Vector3;
    rot: THREE.Euler;
    scale: number;
    explode: number;
    capSlide: number;
    lidOpacity: number;
    ledHex: number;
    shellOpacity: number;
  } {
    const w = window.innerWidth;
    const mobile = w < 920;
    const laptop = !mobile && w < 1260;

    if (this.dimmed) {
      return {
        pos: new THREE.Vector3(mobile ? 0 : laptop ? 2.4 : 2.9, mobile ? 0.5 : 0.45, -2.5),
        rot: new THREE.Euler(0.35, -0.52, 0.1),
        scale: mobile ? 0.65 : laptop ? 0.78 : 0.85,
        explode: 0.0,
        capSlide: 0.4,
        lidOpacity: 1.0,
        ledHex: 0x38bdf8,
        shellOpacity: 1.0,
      };
    }

    // Continuous smoothstep keyframes across u in [0, 1] (zero overshoot at start or end)
    type PoseKey = {
      u: number;
      px: number;
      py: number;
      pz: number;
      rx: number;
      ry: number;
      rz: number;
      scale: number;
      explode: number;
      capSlide: number;
      lidOpacity: number;
      ledHex: number;
    };

    const keys: PoseKey[] = [
      // 0.00: Hero - assembled right-of-center
      {
        u: 0.0,
        px: mobile ? 0 : laptop ? 1.45 : 1.65,
        py: mobile ? 1.15 : -0.06,
        pz: 0,
        rx: 0.42,
        ry: -0.58,
        rz: 0.14,
        scale: mobile ? 0.78 : laptop ? 0.94 : 1.06,
        explode: 0,
        capSlide: 0,
        lidOpacity: 1,
        ledHex: 0x38bdf8,
      },
      // 0.25: Wireless HID - shifts left, cap off showing USB-C plug
      {
        u: 0.25,
        px: mobile ? 0 : laptop ? -1.55 : -1.85,
        py: mobile ? 1.05 : -0.04,
        pz: 0,
        rx: 0.28,
        ry: 0.78,
        rz: -0.08,
        scale: mobile ? 0.75 : laptop ? 0.9 : 1.02,
        explode: 0,
        capSlide: 1,
        lidOpacity: 1,
        ledHex: 0x34d399,
      },
      // 0.41: Arriving at Security - lid stays fully solid until snapped into position
      {
        u: 0.41,
        px: mobile ? 0 : laptop ? 1.55 : 1.85,
        py: mobile ? 1.05 : 0.0,
        pz: 0,
        rx: 0.88,
        ry: -0.32,
        rz: 0.12,
        scale: mobile ? 0.8 : laptop ? 0.96 : 1.08,
        explode: 0.02,
        capSlide: 1,
        lidOpacity: 1.0,
        ledHex: 0xa78bfa,
      },
      // 0.47: Security X-Ray plateau start
      {
        u: 0.47,
        px: mobile ? 0 : laptop ? 1.55 : 1.85,
        py: mobile ? 1.05 : 0.0,
        pz: 0,
        rx: 0.9,
        ry: -0.32,
        rz: 0.12,
        scale: mobile ? 0.8 : laptop ? 0.98 : 1.1,
        explode: 0.06,
        capSlide: 1,
        lidOpacity: 0.26,
        ledHex: 0xa78bfa,
      },
      // 0.56: Security X-Ray plateau end
      {
        u: 0.56,
        px: mobile ? 0 : laptop ? 1.55 : 1.85,
        py: mobile ? 1.05 : 0.0,
        pz: 0,
        rx: 0.86,
        ry: -0.36,
        rz: 0.12,
        scale: mobile ? 0.8 : laptop ? 0.96 : 1.08,
        explode: 0.08,
        capSlide: 1,
        lidOpacity: 0.26,
        ledHex: 0xa78bfa,
      },
      // 0.62: Lid returns solid before exploding into parts
      {
        u: 0.62,
        px: mobile ? 0 : laptop ? 0.82 : 0.95,
        py: mobile ? 0.7 : 0.0,
        pz: 0,
        rx: 0.72,
        ry: -0.48,
        rz: 0.13,
        scale: mobile ? 0.7 : laptop ? 0.86 : 0.96,
        explode: 0.25,
        capSlide: 1,
        lidOpacity: 1.0,
        ledHex: 0x38bdf8,
      },
      // 0.75: Build Your Own - Centered Exploded View (fits cleanly between outer callouts)
      {
        u: 0.75,
        px: 0,
        py: mobile ? 0.24 : -0.1,
        pz: 0,
        rx: 0.54,
        ry: -0.62,
        rz: 0.14,
        scale: mobile ? 0.62 : laptop ? 0.76 : 0.84,
        explode: 1.0,
        capSlide: 1.0,
        lidOpacity: 1.0,
        ledHex: 0x38bdf8,
      },
      // 1.00: Final Hub - calmly re-assembled low-center/right (clamped end pose)
      {
        u: 1.0,
        px: mobile ? 0 : 0.0,
        py: mobile ? 1.1 : 0.55,
        pz: -1.4,
        rx: 0.36,
        ry: -0.42,
        rz: 0.08,
        scale: mobile ? 0.62 : laptop ? 0.68 : 0.74,
        explode: 0.0,
        capSlide: 0.25,
        lidOpacity: 1.0,
        ledHex: 0x38bdf8,
      },
    ];

    const u = Math.max(0, Math.min(1, this.scrollU));
    let k0 = keys[0];
    let k1 = keys[keys.length - 1];
    for (let i = 0; i < keys.length - 1; i++) {
      if (u >= keys[i].u && u <= keys[i + 1].u) {
        k0 = keys[i];
        k1 = keys[i + 1];
        break;
      }
    }
    const span = Math.max(0.0001, k1.u - k0.u);
    const rawT = Math.max(0, Math.min(1, (u - k0.u) / span));
    const st = rawT * rawT * (3 - 2 * rawT); // smoothstep

    let pos = new THREE.Vector3(
      THREE.MathUtils.lerp(k0.px, k1.px, st),
      THREE.MathUtils.lerp(k0.py, k1.py, st),
      THREE.MathUtils.lerp(k0.pz, k1.pz, st),
    );
    let rot = new THREE.Euler(
      THREE.MathUtils.lerp(k0.rx, k1.rx, st),
      THREE.MathUtils.lerp(k0.ry, k1.ry, st),
      THREE.MathUtils.lerp(k0.rz, k1.rz, st),
    );
    let scale = THREE.MathUtils.lerp(k0.scale, k1.scale, st);
    let explode = THREE.MathUtils.lerp(k0.explode, k1.explode, st);
    let capSlide = THREE.MathUtils.lerp(k0.capSlide, k1.capSlide, st);
    let lidOpacity = THREE.MathUtils.lerp(k0.lidOpacity, k1.lidOpacity, st);
    let ledHex = st < 0.5 ? k0.ledHex : k1.ledHex;

    // Toolbar inspect mode overrides parts explosion/transparency
    if (this.inspectMode === 'assembled') {
      explode = 0;
      capSlide = 0;
      lidOpacity = 1;
    } else if (this.inspectMode === 'exploded') {
      explode = 1;
      capSlide = 1;
      lidOpacity = 1.0;
      pos.set(0, mobile ? 0.15 : 0.05, 0);
      rot.set(0.56, -0.68, 0.16);
      scale = mobile ? 0.66 : 1.0;
    } else if (this.inspectMode === 'xray') {
      explode = 0.12;
      capSlide = 1;
      lidOpacity = 0.22;
      rot.set(0.95, -0.25, 0.05);
      scale = mobile ? 0.85 : 1.16;
    }

    return {
      pos,
      rot,
      scale,
      explode,
      capSlide,
      lidOpacity,
      ledHex,
      shellOpacity: 1.0,
    };
  }

  public getProjectedCallouts(): ProjectedCallout[] {
    const out: ProjectedCallout[] = [];
    const w = window.innerWidth;
    const h = window.innerHeight;
    const ids: ProjectedCallout['id'][] = ['esp32', 'ledButtons', 'coupler', 'enclosure'];
    for (const id of ids) {
      this.anchors[id].getWorldPosition(this.tempVec);
      this.tempVec.project(this.camera);
      const visible = this.tempVec.z > -1 && this.tempVec.z < 1;
      out.push({
        id,
        x: (this.tempVec.x * 0.5 + 0.5) * w,
        y: (-this.tempVec.y * 0.5 + 0.5) * h,
        visible,
      });
    }
    return out;
  }

  private readonly handleResize = (): void => {
    const w = window.innerWidth;
    const h = window.innerHeight;
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
    this.renderer.setSize(w, h, false);
  };

  private readonly handlePointerMove = (e: PointerEvent): void => {
    if (e.pointerType === 'touch') return;
    const w = Math.max(1, window.innerWidth);
    const h = Math.max(1, window.innerHeight);
    this.targetPointerX = Math.max(-1, Math.min(1, (e.clientX / w) * 2 - 1));
    this.targetPointerY = Math.max(-1, Math.min(1, (e.clientY / h) * 2 - 1));
  };

  private readonly handlePointerLeave = (): void => {
    this.targetPointerX = 0;
    this.targetPointerY = 0;
  };

  private readonly tick = (): void => {
    if (this.disposed) return;
    this.rafId = requestAnimationFrame(this.tick);

    const dt = Math.min(this.clock.getDelta(), 0.05);
    const t = this.clock.elapsedTime;
    const damp = 1 - Math.exp(-dt * 5.2);

    const target = this.getTargetPose();

    this.curExplode = THREE.MathUtils.lerp(this.curExplode, target.explode, damp);
    this.curCapSlide = THREE.MathUtils.lerp(this.curCapSlide, target.capSlide, damp);
    this.curLidOpacity = THREE.MathUtils.lerp(this.curLidOpacity, target.lidOpacity, damp);
    this.curShellOpacity = THREE.MathUtils.lerp(this.curShellOpacity, target.shellOpacity, damp);

    // Apply multi-part exploded displacements along exact OpenSCAD axes
    this.lidGroup.position.set(0, 0, this.curExplode * 19.5);
    this.espGroup.position.set(0, 0, this.curExplode * 7.2);
    this.couplerGroup.position.set(0, this.curExplode * 13.5, this.curExplode * 3.0);
    this.capGroup.position.set(0, this.curCapSlide * 11.0 + this.curExplode * 20.5, 0);
    this.screwsGroup.position.set(0, 0, this.curExplode * 28.0);

    // Materials opacity / X-ray with 2-pass depth pre-pass for all enclosure shells
    // so internal ribs, bosses and back faces never double-blend during transitions.
    const applyTranslucentMat = (
      mat: THREE.MeshStandardMaterial,
      depthMesh: THREE.Mesh | null,
      op: number,
    ) => {
      const clamped = Math.max(0, Math.min(1, op));
      const wantTransparent = clamped < 0.99;
      if (depthMesh) {
        depthMesh.visible = wantTransparent && clamped > 0.001;
      }
      if (mat.transparent !== wantTransparent) {
        mat.transparent = wantTransparent;
        mat.depthWrite = !wantTransparent;
        mat.depthFunc = THREE.LessEqualDepth;
        mat.needsUpdate = true;
      }
      mat.opacity = wantTransparent ? clamped : 1;
    };
    applyTranslucentMat(this.bottomMat, this.bottomDepthPrepassMesh, this.curShellOpacity);
    applyTranslucentMat(
      this.lidMat,
      this.lidDepthPrepassMesh,
      this.curLidOpacity * this.curShellOpacity,
    );
    applyTranslucentMat(this.capMat, this.capDepthPrepassMesh, this.curShellOpacity);

    // LED color & breathing pulse
    this.targetLedColor.setHex(target.ledHex);
    const desiredLed = this.manualLedOverride ?? this.targetLedColor;
    this.curLedColor.lerp(desiredLed, damp);
    const pulse = 2.6 + Math.sin(t * 2.8) * 0.9;
    this.ledMat.color.copy(this.curLedColor);
    this.ledMat.emissive.copy(this.curLedColor);
    this.ledMat.emissiveIntensity = pulse;
    this.ledLight.color.copy(this.curLedColor);
    this.ledLight.intensity = 1.4 + Math.sin(t * 2.8) * 0.45;
    this.rimLight.color.copy(this.curLedColor);

    // ── Animate minimalist 3D backdrop & contextual CAD overlays ──
    this.backdropGroup.position.z = -0.8 + this.scrollU * 1.35;
    if (this.floorGlowMesh && this.floorGlowMat) {
      this.floorGlowMesh.position.set(
        this.curPos.x,
        0.02,
        this.curPos.z - this.backdropGroup.position.z,
      );
      this.floorGlowMat.color.copy(this.curLedColor);
    }

    let bleStrength = 1 - smoothstep(0.34, 0.44, this.scrollU);
    if (this.dimmed) bleStrength *= 0.35;
    if (this.inspectMode === 'exploded' || this.inspectMode === 'xray') bleStrength = 0;
    this.bleRingsGroup.visible = bleStrength > 0.01;
    if (this.bleRingsGroup.visible) {
      this.bleRingsGroup.position.set(
        this.curPos.x,
        0.03,
        this.curPos.z - this.backdropGroup.position.z,
      );
      for (let i = 0; i < this.bleRings.length; i++) {
        const phase = (t * 0.28 + i / this.bleRings.length) % 1;
        const rScale = 0.75 + phase * 3.6;
        this.bleRings[i].line.scale.setScalar(rScale);
        this.bleRings[i].mat.color.copy(this.curLedColor);
        this.bleRings[i].mat.opacity =
          Math.sin(phase * Math.PI) * (1 - phase) * bleStrength * 0.34;
      }
    }

    const xrayStrength = smoothstep(0.08, 0.55, 1 - this.curLidOpacity);
    this.xrayRingGroup.visible = xrayStrength > 0.01;
    if (this.xrayRingGroup.visible && this.xrayOuterRing && this.xrayInnerRing) {
      this.xrayOuterRing.rotation.z = t * 0.25;
      this.xrayInnerRing.rotation.z = -t * 0.18;
      if (this.xrayOuterMat) {
        this.xrayOuterMat.color.copy(this.curLedColor);
        this.xrayOuterMat.opacity = xrayStrength * 0.48;
      }
      if (this.xrayInnerMat) {
        this.xrayInnerMat.color.copy(this.curLedColor);
        this.xrayInnerMat.opacity = xrayStrength * 0.42;
      }
    }

    const explodeStrength = smoothstep(0.18, 0.72, this.curExplode);
    this.guideLinesGroup.visible = explodeStrength > 0.01;
    if (this.guideLinesGroup.visible && this.guideLinesMat) {
      this.guideLinesMat.opacity = explodeStrength * 0.36;
      if (this.screwAxesGroup) {
        this.screwAxesGroup.scale.set(1, 1, TOTAL_H - 1.5 + this.curExplode * 26.5);
      }
      if (this.usbAxisLine) {
        this.usbAxisLine.scale.set(
          1,
          OUTER_L - ESP_Y1 + this.curCapSlide * 11.0 + this.curExplode * 20.5,
          1,
        );
      }
    }

    const cadAlpha = smoothstep(0.32, 0.82, this.curExplode);
    this.cadDimsGroup.visible = cadAlpha > 0.01;
    if (this.cadDimsGroup.visible) {
      if (this.cadLinesMat) this.cadLinesMat.opacity = cadAlpha * 0.42;
      for (const m of this.cadLabelMats) {
        m.opacity = cadAlpha * 0.82;
      }
    }

    if (!this.orbitEnabled) {
      this.curPointerX = THREE.MathUtils.lerp(this.curPointerX, this.targetPointerX, damp * 0.65);
      this.curPointerY = THREE.MathUtils.lerp(this.curPointerY, this.targetPointerY, damp * 0.65);

      this.curPos.lerp(target.pos, damp);
      this.curScale = THREE.MathUtils.lerp(this.curScale, target.scale, damp);
      this.curRot.x = THREE.MathUtils.lerp(this.curRot.x, target.rot.x, damp);
      this.curRot.y = THREE.MathUtils.lerp(this.curRot.y, target.rot.y, damp);
      this.curRot.z = THREE.MathUtils.lerp(this.curRot.z, target.rot.z, damp);

      // Gentle ambient float + subtle pointer parallax tilt
      this.worldRoot.position.set(
        this.curPos.x,
        this.curPos.y + Math.sin(t * 1.15) * 0.09,
        this.curPos.z,
      );
      this.worldRoot.rotation.set(
        this.curRot.x + Math.cos(t * 0.7) * 0.03 + this.curPointerY * 0.045,
        this.curRot.y + Math.sin(t * 0.55) * 0.05 + this.curPointerX * 0.065,
        this.curRot.z,
      );
      this.worldRoot.scale.setScalar(this.curScale);

      // Smoothly return camera with subtle pointer offset and adaptive distance for narrow viewports
      const aspect = window.innerWidth / Math.max(1, window.innerHeight);
      const baseZ = aspect < 0.72 ? 11.4 : aspect < 1.0 ? 10.2 : 9.2;
      this.camTargetPos.set(this.curPointerX * 0.42, 1.35 - this.curPointerY * 0.24, baseZ);
      this.camera.position.lerp(this.camTargetPos, damp);
      this.camera.lookAt(0, 0, 0);
    } else {
      this.controls.update();
    }

    if (this.dustPoints) {
      this.dustPoints.rotation.y = t * 0.015;
      this.dustPoints.position.x = -this.curPointerX * 0.25;
      this.dustPoints.position.y = this.scrollU * 0.9 + Math.sin(t * 0.35) * 0.08;
    }

    this.renderer.render(this.scene, this.camera);

    if (this.onFrame) {
      this.onFrame(this.getProjectedCallouts(), this.curExplode);
    }
  };

  public dispose(): void {
    this.disposed = true;
    cancelAnimationFrame(this.rafId);
    window.removeEventListener('resize', this.handleResize);
    window.removeEventListener('pointermove', this.handlePointerMove);
    document.removeEventListener('mouseleave', this.handlePointerLeave);
    for (const item of this.disposables) {
      item.dispose();
    }
    this.controls.dispose();
    this.depthPrepassMat.dispose();
    this.pmrem.dispose();
    this.renderer.dispose();
  }
}
