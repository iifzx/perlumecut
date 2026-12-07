// SPDX-License-Identifier: AGPL-3.0-or-later

//! `VK_OHOS_native_buffer`: the Vulkan door into an `OH_NativeBuffer`.
//!
//! `docs/24` §二 asked whether the driver lets a compositor write straight
//! into the encoder's own surface buffer. The answer from the extension
//! list was "the door is there" (`VK_OHOS_external_memory`,
//! `VK_OHOS_native_buffer`), but `ash` carries no OHOS structs, so the two
//! paths are written by hand here, exactly as the device's
//! `vulkan_ohos.h` / `vulkan_core.h` spell them:
//!
//! * `VkNativeBufferOHOS { sType, pNext, handle }` chained into
//!   `VkImageCreateInfo` - the image *is* the native buffer (the
//!   `VK_STRUCTURE_TYPE_NATIVE_BUFFER_OHOS = 1000453001` route);
//! * `VkExternalMemoryImageCreateInfo` + `VkImportNativeBufferInfoOHOS`
//!   bound to `VkDeviceMemory` - the external-memory route, with
//!   `VK_EXTERNAL_MEMORY_HANDLE_TYPE_OH_NATIVE_BUFFER_BIT_OHOS = 0x8000`.
//!
//! `vkGetNativeBufferPropertiesOHOS` is resolved through
//! `vkGetDeviceProcAddr`, not linked: the NDK's `libvulkan.so` exports it,
//! but the Rust binding has no declaration for it.
//!
//! Everything here is unsafe and probe-grade: one image, one clear, one
//! fence. The point is to answer "does this work at all" before any of it
//! is wired into the compositor.

#![allow(non_snake_case)]
// 探针模块：每个入口本身已是 unsafe fn，函数体里逐个再包一层 unsafe 只
// 增加噪声——对外的安全性契约写在类型注释里。
#![allow(unsafe_op_in_unsafe_fn)]

use core::ffi::{c_char, c_void};
use core::ptr;

use ash::vk;

/// `VK_STRUCTURE_TYPE_NATIVE_BUFFER_OHOS` (vulkan_core.h).
const ST_NATIVE_BUFFER_OHOS: vk::StructureType = vk::StructureType::from_raw(1_000_453_001);
/// `VK_STRUCTURE_TYPE_NATIVE_BUFFER_PROPERTIES_OHOS`.
const ST_NATIVE_BUFFER_PROPERTIES_OHOS: vk::StructureType =
    vk::StructureType::from_raw(1_000_452_001);
/// `VK_STRUCTURE_TYPE_IMPORT_NATIVE_BUFFER_INFO_OHOS`.
const ST_IMPORT_NATIVE_BUFFER_INFO_OHOS: vk::StructureType =
    vk::StructureType::from_raw(1_000_452_003);
/// `VK_EXTERNAL_MEMORY_HANDLE_TYPE_OH_NATIVE_BUFFER_BIT_OHOS` (the
/// non-deprecated spelling in this SDK's `vulkan_core.h`).
const HANDLE_TYPE_OH_NATIVE_BUFFER: u32 = 0x0000_8000;

/// `VkNativeBufferOHOS` (vulkan_ohos.h): a native buffer as an image.
#[repr(C)]
struct VkNativeBufferOHOS {
    s_type: vk::StructureType,
    p_next: *const c_void,
    handle: *mut c_void,
}

/// `VkNativeBufferPropertiesOHOS` (vulkan_ohos.h).
#[repr(C)]
pub struct VkNativeBufferPropertiesOHOS {
    s_type: vk::StructureType,
    p_next: *mut c_void,
    /// The buffer's size, as the driver reports it.
    pub allocation_size: vk::DeviceSize,
    /// The memory types this buffer is compatible with.
    pub memory_type_bits: u32,
}

/// `VkImportNativeBufferInfoOHOS` (vulkan_ohos.h): a native buffer as
/// device memory.
#[repr(C)]
struct VkImportNativeBufferInfoOHOS {
    s_type: vk::StructureType,
    p_next: *const c_void,
    buffer: *mut c_void,
}

type GetNativeBufferProperties = unsafe extern "system" fn(
    vk::Device,
    *const c_void,
    *mut VkNativeBufferPropertiesOHOS,
) -> vk::Result;

/// What one import came to: the image, the memory behind it where the
/// second route allocated some, and the driver's own numbers.
pub struct Imported {
    pub image: vk::Image,
    pub memory: Option<vk::DeviceMemory>,
    /// `"native-buffer"` or `"external-memory"`.
    pub via: &'static str,
    pub allocation_size: u64,
    pub memory_type_bits: u32,
    pub memory_requirements: vk::MemoryRequirements,
    /// The `VkResult` of the first route, when it was tried and refused.
    pub first_refusal: Option<i32>,
}

/// Two NV12 images bound into one imported native-buffer allocation: luma
/// at offset zero and interleaved chroma at `stride * height`.
pub struct ImportedNv12 {
    pub y_image: vk::Image,
    pub uv_image: vk::Image,
    pub memory: vk::DeviceMemory,
    pub y_requirements: vk::MemoryRequirements,
    pub uv_requirements: vk::MemoryRequirements,
    pub uv_offset: u64,
}

/// A bare Vulkan device for the probe: no surface, one graphics queue,
/// the two OHOS extensions on.
pub struct Probe {
    pub entry: ash::Entry,
    instance: Option<ash::Instance>,
    pub device: ash::Device,
    pub queue: vk::Queue,
    pub family: u32,
    pub physical: vk::PhysicalDevice,
    get_props: GetNativeBufferProperties,
    pub extension_note: String,
    owns_device: bool,
}

impl Probe {
    /// Opens the loader and makes a device with the OHOS extensions.
    pub unsafe fn new() -> Result<Self, String> {
        let entry = ash::Entry::load()
            .or_else(|_| ash::Entry::load_from("libvulkan.so"))
            .map_err(|error| format!("loader: {error}"))?;
        let app = vk::ApplicationInfo::default().api_version(vk::make_api_version(0, 1, 1, 0));
        let create = vk::InstanceCreateInfo::default().application_info(&app);
        let instance = entry
            .create_instance(&create, None)
            .map_err(|error| format!("instance: {error:?}"))?;
        let physical = instance
            .enumerate_physical_devices()
            .map_err(|error| format!("devices: {error:?}"))?
            .into_iter()
            .next()
            .ok_or_else(|| "devices: none".to_owned())?;
        let extensions = instance
            .enumerate_device_extension_properties(physical)
            .unwrap_or_default();
        let names: Vec<String> = extensions
            .iter()
            .filter_map(|property| property.extension_name_as_c_str().ok())
            .map(|name| name.to_string_lossy().into_owned())
            .collect();
        let enabled: Vec<&core::ffi::CStr> = [
            names
                .iter()
                .any(|n| n == "VK_OHOS_external_memory")
                .then_some(c"VK_OHOS_external_memory"),
            names
                .iter()
                .any(|n| n == "VK_OHOS_native_buffer")
                .then_some(c"VK_OHOS_native_buffer"),
        ]
        .into_iter()
        .flatten()
        .collect();
        let enabled_names: Vec<*const c_char> = enabled.iter().map(|name| name.as_ptr()).collect();
        let families = instance.get_physical_device_queue_family_properties(physical);
        let family = families
            .iter()
            .position(|family| family.queue_flags.contains(vk::QueueFlags::GRAPHICS))
            .ok_or_else(|| "queue: no graphics family".to_owned())? as u32;
        let priorities = [1.0f32];
        let queue_create = [vk::DeviceQueueCreateInfo::default()
            .queue_family_index(family)
            .queue_priorities(&priorities)];
        let device_create = vk::DeviceCreateInfo::default()
            .queue_create_infos(&queue_create)
            .enabled_extension_names(&enabled_names);
        let device = instance
            .create_device(physical, &device_create, None)
            .map_err(|error| format!("device: {error:?}"))?;
        let pointer = instance
            .get_device_proc_addr(device.handle(), c"vkGetNativeBufferPropertiesOHOS".as_ptr());
        let Some(pointer) = pointer else {
            return Err("vkGetNativeBufferPropertiesOHOS: no device entry point".to_owned());
        };
        let get_props: GetNativeBufferProperties = core::mem::transmute(pointer);
        let queue = device.get_device_queue(family, 0);
        let extension_note = format!(
            "enabled: {} of {} device extensions · queue family {family}",
            enabled.len(),
            names.len()
        );
        Ok(Self {
            entry,
            instance: Some(instance),
            device,
            queue,
            family,
            physical,
            get_props,
            extension_note,
            owns_device: true,
        })
    }

    /// Borrows the Vulkan device already owned by wgpu. Images imported here
    /// can then be wrapped by that same device without crossing devices.
    pub unsafe fn from_wgpu(device: &concat_render::wgpu::Device) -> Result<Self, String> {
        let Some(hal) = device.as_hal::<wgpu_hal::api::Vulkan>() else {
            return Err("wgpu: not a Vulkan device".to_owned());
        };
        let entry = ash::Entry::load()
            .or_else(|_| ash::Entry::load_from("libvulkan.so"))
            .map_err(|error| format!("loader: {error}"))?;
        let raw = hal.raw_device();
        let pointer = hal
            .shared_instance()
            .raw()
            .get_device_proc_addr(raw.handle(), c"vkGetNativeBufferPropertiesOHOS".as_ptr());
        let Some(pointer) = pointer else {
            return Err("vkGetNativeBufferPropertiesOHOS: no device entry point".to_owned());
        };
        let get_props: GetNativeBufferProperties = core::mem::transmute(pointer);
        let enabled: Vec<&str> = hal
            .enabled_device_extensions()
            .iter()
            .filter_map(|name| name.to_str().ok())
            .filter(|name| name.contains("VK_OHOS_"))
            .collect();
        if !enabled
            .iter()
            .any(|name| *name == "VK_OHOS_external_memory")
        {
            return Err("wgpu: VK_OHOS_external_memory is not enabled".to_owned());
        }
        Ok(Self {
            entry,
            instance: None,
            device: raw.clone(),
            queue: vk::Queue::null(),
            family: hal.queue_index(),
            physical: hal.raw_physical_device(),
            get_props,
            extension_note: format!("wgpu Vulkan device · enabled: {}", enabled.join(", ")),
            owns_device: false,
        })
    }

    /// Asks the driver what it makes of `native` (`vkGetNativeBufferPropertiesOHOS`).
    pub unsafe fn properties(
        &self,
        native: *mut c_void,
    ) -> Result<VkNativeBufferPropertiesOHOS, String> {
        let mut properties = VkNativeBufferPropertiesOHOS {
            s_type: ST_NATIVE_BUFFER_PROPERTIES_OHOS,
            p_next: ptr::null_mut(),
            allocation_size: 0,
            memory_type_bits: 0,
        };
        let result = (self.get_props)(self.device.handle(), native, &mut properties);
        if result != vk::Result::SUCCESS {
            return Err(format!("vkGetNativeBufferPropertiesOHOS: {result:?}"));
        }
        Ok(properties)
    }

    /// Imports `handle` (`OHBufferHandle *`) and `native` (`OH_NativeBuffer
    /// *`) as a `width`x`height` image of `format`. The native-buffer route
    /// is tried first; a refusal falls through to the external-memory one.
    pub unsafe fn import(
        &self,
        handle: *mut c_void,
        native: *mut c_void,
        width: u32,
        height: u32,
        format: vk::Format,
        properties: &VkNativeBufferPropertiesOHOS,
        force_external: bool,
    ) -> Result<Imported, String> {
        let usage = vk::ImageUsageFlags::COLOR_ATTACHMENT
            | vk::ImageUsageFlags::TRANSFER_SRC
            | vk::ImageUsageFlags::TRANSFER_DST
            | vk::ImageUsageFlags::SAMPLED;
        let extent = vk::Extent3D {
            width,
            height,
            depth: 1,
        };
        let native_buffer = VkNativeBufferOHOS {
            s_type: ST_NATIVE_BUFFER_OHOS,
            p_next: ptr::null(),
            handle,
        };
        let mut first = vk::ImageCreateInfo::default()
            .image_type(vk::ImageType::TYPE_2D)
            .format(format)
            .extent(extent)
            .mip_levels(1)
            .array_layers(1)
            .samples(vk::SampleCountFlags::TYPE_1)
            .tiling(vk::ImageTiling::OPTIMAL)
            .usage(usage)
            .sharing_mode(vk::SharingMode::EXCLUSIVE)
            .initial_layout(vk::ImageLayout::UNDEFINED);
        first.p_next = &native_buffer as *const _ as *const c_void;
        let first_result = if force_external {
            Err(vk::Result::ERROR_FORMAT_NOT_SUPPORTED)
        } else {
            self.device.create_image(&first, None)
        };
        if let Ok(image) = first_result {
            let memory_requirements = self.device.get_image_memory_requirements(image);
            return Ok(Imported {
                image,
                memory: None,
                via: "native-buffer",
                allocation_size: properties.allocation_size,
                memory_type_bits: properties.memory_type_bits,
                memory_requirements,
                first_refusal: None,
            });
        }
        let refusal = match first_result {
            Ok(_) => 0,
            Err(error) => error.as_raw(),
        };
        let external = vk::ExternalMemoryImageCreateInfo::default().handle_types(
            vk::ExternalMemoryHandleTypeFlags::from_raw(HANDLE_TYPE_OH_NATIVE_BUFFER),
        );
        let mut second = vk::ImageCreateInfo::default()
            .image_type(vk::ImageType::TYPE_2D)
            .format(format)
            .extent(extent)
            .mip_levels(1)
            .array_layers(1)
            .samples(vk::SampleCountFlags::TYPE_1)
            .tiling(vk::ImageTiling::OPTIMAL)
            .usage(usage)
            .sharing_mode(vk::SharingMode::EXCLUSIVE)
            .initial_layout(vk::ImageLayout::UNDEFINED);
        second.p_next = &external as *const _ as *const c_void;
        let image = self.device.create_image(&second, None).map_err(|error| {
            format!(
                "create_image: native-buffer {refusal}, external-memory {:?}",
                error
            )
        })?;
        let memory_requirements = self.device.get_image_memory_requirements(image);
        let compatible = properties.memory_type_bits & memory_requirements.memory_type_bits;
        let Some(type_index) = (0..32).find(|index| compatible & (1 << index) != 0) else {
            self.device.destroy_image(image, None);
            return Err(format!(
                "import: no memory type offered (native {:#x}, image {:#x})",
                properties.memory_type_bits, memory_requirements.memory_type_bits
            ));
        };
        let import = VkImportNativeBufferInfoOHOS {
            s_type: ST_IMPORT_NATIVE_BUFFER_INFO_OHOS,
            p_next: ptr::null(),
            buffer: native,
        };
        let mut allocate = vk::MemoryAllocateInfo::default()
            .allocation_size(memory_requirements.size)
            .memory_type_index(type_index);
        allocate.p_next = &import as *const _ as *const c_void;
        let memory = self
            .device
            .allocate_memory(&allocate, None)
            .map_err(|error| {
                self.device.destroy_image(image, None);
                format!("allocate_memory: native-buffer {refusal}, import {error:?}")
            })?;
        if let Err(error) = self.device.bind_image_memory(image, memory, 0) {
            self.device.destroy_image(image, None);
            self.device.free_memory(memory, None);
            return Err(format!("bind_image_memory: {error:?}"));
        }
        Ok(Imported {
            image,
            memory: Some(memory),
            via: "external-memory",
            allocation_size: properties.allocation_size,
            memory_type_bits: properties.memory_type_bits,
            memory_requirements,
            first_refusal: Some(refusal),
        })
    }

    /// Imports one NV12 native buffer as two external-memory images sharing
    /// a single allocation. The chroma image begins at the encoder's own
    /// plane offset, `stride * height`; its Rg8 width is half the byte stride.
    pub unsafe fn import_nv12(
        &self,
        native: *mut c_void,
        stride: u32,
        height: u32,
        properties: &VkNativeBufferPropertiesOHOS,
        storage: bool,
    ) -> Result<ImportedNv12, String> {
        if stride == 0 || height == 0 || !stride.is_multiple_of(2) || !height.is_multiple_of(2) {
            return Err("import_nv12: stride and height must fit an even NV12 frame".to_owned());
        }
        let usage = vk::ImageUsageFlags::COLOR_ATTACHMENT
            | vk::ImageUsageFlags::TRANSFER_SRC
            | vk::ImageUsageFlags::TRANSFER_DST
            | vk::ImageUsageFlags::SAMPLED
            | if storage {
                vk::ImageUsageFlags::STORAGE
            } else {
                vk::ImageUsageFlags::empty()
            };
        let external = vk::ExternalMemoryImageCreateInfo::default().handle_types(
            vk::ExternalMemoryHandleTypeFlags::from_raw(HANDLE_TYPE_OH_NATIVE_BUFFER),
        );
        let image = |width: u32, height: u32, format: vk::Format| {
            let mut create = vk::ImageCreateInfo::default()
                .image_type(vk::ImageType::TYPE_2D)
                .format(format)
                .extent(vk::Extent3D {
                    width,
                    height,
                    depth: 1,
                })
                .mip_levels(1)
                .array_layers(1)
                .samples(vk::SampleCountFlags::TYPE_1)
                .tiling(vk::ImageTiling::OPTIMAL)
                .usage(usage)
                .sharing_mode(vk::SharingMode::EXCLUSIVE)
                .initial_layout(vk::ImageLayout::UNDEFINED);
            create.p_next = &external as *const _ as *const c_void;
            self.device.create_image(&create, None)
        };
        let y_image = image(stride, height, vk::Format::R8_UNORM)
            .map_err(|error| format!("import_nv12: create Y image: {error:?}"))?;
        let uv_image = match image(stride / 2, height / 2, vk::Format::R8G8_UNORM) {
            Ok(image) => image,
            Err(error) => {
                self.device.destroy_image(y_image, None);
                return Err(format!("import_nv12: create UV image: {error:?}"));
            }
        };
        let y_requirements = self.device.get_image_memory_requirements(y_image);
        let uv_requirements = self.device.get_image_memory_requirements(uv_image);
        let uv_offset = u64::from(stride) * u64::from(height);
        let uv_alignment = u64::from(uv_requirements.alignment.max(1));
        if uv_offset % uv_alignment != 0 {
            self.device.destroy_image(y_image, None);
            self.device.destroy_image(uv_image, None);
            return Err(format!(
                "import_nv12: plane offset {uv_offset} is not aligned to {}",
                uv_requirements.alignment
            ));
        }
        let needed = uv_offset + u64::from(uv_requirements.size);
        if needed > properties.allocation_size {
            self.device.destroy_image(y_image, None);
            self.device.destroy_image(uv_image, None);
            return Err(format!(
                "import_nv12: planes need {needed} bytes, native buffer has {}",
                properties.allocation_size
            ));
        }
        let compatible = properties.memory_type_bits
            & y_requirements.memory_type_bits
            & uv_requirements.memory_type_bits;
        let Some(type_index) = (0..32).find(|index| compatible & (1 << index) != 0) else {
            self.device.destroy_image(y_image, None);
            self.device.destroy_image(uv_image, None);
            return Err(format!(
                "import_nv12: no shared memory type (native {:#x}, Y {:#x}, UV {:#x})",
                properties.memory_type_bits,
                y_requirements.memory_type_bits,
                uv_requirements.memory_type_bits
            ));
        };
        let import = VkImportNativeBufferInfoOHOS {
            s_type: ST_IMPORT_NATIVE_BUFFER_INFO_OHOS,
            p_next: ptr::null(),
            buffer: native,
        };
        let mut allocate = vk::MemoryAllocateInfo::default()
            .allocation_size(properties.allocation_size)
            .memory_type_index(type_index);
        allocate.p_next = &import as *const _ as *const c_void;
        let memory = match self.device.allocate_memory(&allocate, None) {
            Ok(memory) => memory,
            Err(error) => {
                self.device.destroy_image(y_image, None);
                self.device.destroy_image(uv_image, None);
                return Err(format!("import_nv12: allocate_memory: {error:?}"));
            }
        };
        if let Err(error) = self.device.bind_image_memory(y_image, memory, 0) {
            self.device.destroy_image(y_image, None);
            self.device.destroy_image(uv_image, None);
            self.device.free_memory(memory, None);
            return Err(format!("import_nv12: bind Y image: {error:?}"));
        }
        if let Err(error) = self.device.bind_image_memory(uv_image, memory, uv_offset) {
            self.device.destroy_image(y_image, None);
            self.device.destroy_image(uv_image, None);
            self.device.free_memory(memory, None);
            return Err(format!("import_nv12: bind UV image: {error:?}"));
        }
        Ok(ImportedNv12 {
            y_image,
            uv_image,
            memory,
            y_requirements,
            uv_requirements,
            uv_offset,
        })
    }

    /// Clears `image` to `color` with one render pass and a fence, and
    /// returns the nanoseconds the submit and the wait took.
    pub unsafe fn clear(
        &self,
        image: vk::Image,
        width: u32,
        height: u32,
        color: [f32; 4],
    ) -> Result<u64, String> {
        self.clear_region(image, width, height, color, 0, 0, width, height)
    }

    /// Clears only a rectangle, leaving the rest of the image untouched.
    pub unsafe fn clear_region(
        &self,
        image: vk::Image,
        width: u32,
        height: u32,
        color: [f32; 4],
        x: u32,
        y: u32,
        clear_width: u32,
        clear_height: u32,
    ) -> Result<u64, String> {
        if x >= width || y >= height || clear_width == 0 || clear_height == 0 {
            return Err("clear_region: empty rectangle".to_owned());
        }
        if self.queue == vk::Queue::null() {
            return Err("clear: borrowed wgpu probe has no standalone queue".to_owned());
        }
        let view = self
            .device
            .create_image_view(
                &vk::ImageViewCreateInfo::default()
                    .image(image)
                    .view_type(vk::ImageViewType::TYPE_2D)
                    .format(vk::Format::R8G8B8A8_UNORM)
                    .subresource_range(vk::ImageSubresourceRange {
                        aspect_mask: vk::ImageAspectFlags::COLOR,
                        base_mip_level: 0,
                        level_count: 1,
                        base_array_layer: 0,
                        layer_count: 1,
                    }),
                None,
            )
            .map_err(|error| format!("image_view: {error:?}"))?;
        let attachment = [vk::AttachmentDescription::default()
            .format(vk::Format::R8G8B8A8_UNORM)
            .samples(vk::SampleCountFlags::TYPE_1)
            .load_op(vk::AttachmentLoadOp::CLEAR)
            .store_op(vk::AttachmentStoreOp::STORE)
            .stencil_load_op(vk::AttachmentLoadOp::DONT_CARE)
            .stencil_store_op(vk::AttachmentStoreOp::DONT_CARE)
            .initial_layout(vk::ImageLayout::UNDEFINED)
            .final_layout(vk::ImageLayout::COLOR_ATTACHMENT_OPTIMAL)];
        let reference = [vk::AttachmentReference {
            attachment: 0,
            layout: vk::ImageLayout::COLOR_ATTACHMENT_OPTIMAL,
        }];
        let subpass = [vk::SubpassDescription::default()
            .pipeline_bind_point(vk::PipelineBindPoint::GRAPHICS)
            .color_attachments(&reference)];
        let render_pass = self
            .device
            .create_render_pass(
                &vk::RenderPassCreateInfo::default()
                    .attachments(&attachment)
                    .subpasses(&subpass),
                None,
            )
            .map_err(|error| format!("render_pass: {error:?}"))?;
        let framebuffer = self
            .device
            .create_framebuffer(
                &vk::FramebufferCreateInfo::default()
                    .render_pass(render_pass)
                    .attachments(std::slice::from_ref(&view))
                    .width(width)
                    .height(height)
                    .layers(1),
                None,
            )
            .map_err(|error| format!("framebuffer: {error:?}"))?;
        let pool = self
            .device
            .create_command_pool(
                &vk::CommandPoolCreateInfo::default()
                    .queue_family_index(self.family)
                    .flags(vk::CommandPoolCreateFlags::TRANSIENT),
                None,
            )
            .map_err(|error| format!("command_pool: {error:?}"))?;
        let command = self
            .device
            .allocate_command_buffers(
                &vk::CommandBufferAllocateInfo::default()
                    .command_pool(pool)
                    .level(vk::CommandBufferLevel::PRIMARY)
                    .command_buffer_count(1),
            )
            .map_err(|error| format!("command_buffer: {error:?}"))?[0];
        self.device
            .begin_command_buffer(
                command,
                &vk::CommandBufferBeginInfo::default()
                    .flags(vk::CommandBufferUsageFlags::ONE_TIME_SUBMIT),
            )
            .map_err(|error| format!("begin: {error:?}"))?;
        let clear = [vk::ClearValue {
            color: vk::ClearColorValue { float32: color },
        }];
        let begin = vk::RenderPassBeginInfo::default()
            .render_pass(render_pass)
            .framebuffer(framebuffer)
            .render_area(vk::Rect2D {
                offset: vk::Offset2D {
                    x: x as i32,
                    y: y as i32,
                },
                extent: vk::Extent2D {
                    width: clear_width.min(width - x),
                    height: clear_height.min(height - y),
                },
            })
            .clear_values(&clear);
        self.device
            .cmd_begin_render_pass(command, &begin, vk::SubpassContents::INLINE);
        self.device.cmd_end_render_pass(command);
        self.device
            .end_command_buffer(command)
            .map_err(|error| format!("end: {error:?}"))?;
        let fence = self
            .device
            .create_fence(&vk::FenceCreateInfo::default(), None)
            .map_err(|error| format!("fence: {error:?}"))?;
        let submits = [vk::SubmitInfo::default().command_buffers(std::slice::from_ref(&command))];
        let started = std::time::Instant::now();
        let _ = self.device.queue_submit(self.queue, &submits, fence);
        self.device
            .wait_for_fences(std::slice::from_ref(&fence), true, u64::MAX)
            .map_err(|error| format!("wait: {error:?}"))?;
        let elapsed = started.elapsed().as_nanos() as u64;

        self.device.destroy_fence(fence, None);
        self.device.destroy_command_pool(pool, None);
        self.device.destroy_framebuffer(framebuffer, None);
        self.device.destroy_render_pass(render_pass, None);
        self.device.destroy_image_view(view, None);
        Ok(elapsed)
    }

    pub unsafe fn wait_idle(&self) -> Result<u64, String> {
        let started = std::time::Instant::now();
        self.device
            .device_wait_idle()
            .map_err(|error| format!("device_wait_idle: {error:?}"))?;
        Ok(started.elapsed().as_nanos() as u64)
    }

    pub unsafe fn drop_image(&self, imported: &Imported) {
        self.device.destroy_image(imported.image, None);
        if let Some(memory) = imported.memory {
            self.device.free_memory(memory, None);
        }
    }
}

impl Drop for Probe {
    fn drop(&mut self) {
        unsafe {
            if self.owns_device {
                self.device.destroy_device(None);
            }
            if let Some(instance) = self.instance.take() {
                instance.destroy_instance(None);
            }
            let _ = &self.entry;
        }
    }
}
