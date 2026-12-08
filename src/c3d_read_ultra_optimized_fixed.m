function data = c3d_read_ultra_optimized_fixed(filename, verbose)
%C3D_READ_ULTRA_OPTIMIZED_FIXED Fast vectorized pure-MATLAB C3D binary reader.
%   DATA = C3D_READ_ULTRA_OPTIMIZED_FIXED(FILENAME) reads 3D marker trajectories,
%   camera masks, residuals, and analog channels from a standard .c3d file without
%   external dependencies (such as BTK or ezc3d). Supports both floating-point
%   (Scale < 0) and 16-bit integer (Scale >= 0) formats, markers-only files,
%   analog-only files, Intel little-endian, MIPS big-endian, and DEC VAX encoding.
%
%   DATA = C3D_READ_ULTRA_OPTIMIZED_FIXED(FILENAME, VERBOSE) prints header and
%   summary diagnostics when VERBOSE is true (default: false).

    if nargin < 2 || isempty(verbose)
        verbose = false;
    end

    fid = fopen(filename, 'r', 'l');
    if fid == -1
        error('c3d_read_ultra_optimized_fixed:FileOpenError', 'Cannot open file: %s', filename);
    end

    % 1. Header preamble and C3D magic key (80 == 0x50)
    try
        fseek(fid, 0, 'bof');
        NrecordFirstParameterblock = fread(fid, 1, 'uint8');
        key = fread(fid, 1, 'uint8');
        if isempty(key) || key ~= 80
            error('c3d_read_ultra_optimized_fixed:InvalidFormat', 'Invalid C3D file format.');
        end

        % 2. Processor type in parameter block byte 4 (84=Intel, 85=DEC VAX, 86=SGI/MIPS)
        fseek(fid, 512 * (NrecordFirstParameterblock - 1) + 3, 'bof');
        proctype = fread(fid, 1, 'uint8') - 83;
        if proctype == 2
            fclose(fid);
            fid = fopen(filename, 'r', 'd'); % DEC VAX little-endian D-float
        elseif proctype == 3
            fclose(fid);
            fid = fopen(filename, 'r', 'b'); % IEEE big-endian
        end
    catch err
        closeIfOpen(fid);
        rethrow(err);
    end
    cleanupObj = onCleanup(@() closeIfOpen(fid)); %#ok<NASGU>

    % 3. Standard 512-byte C3D header fields (words 2..12)
    fseek(fid, 2, 'bof');
    Nmarkers = double(fread(fid, 1, 'uint16'));
    NanalogSamplesPerVideoFrame = double(fread(fid, 1, 'uint16'));
    StartFrame = double(fread(fid, 1, 'uint16'));
    EndFrame = double(fread(fid, 1, 'uint16'));
    fread(fid, 1, 'uint16'); % MaxInterpolationGap (unused)
    Scale = double(fread(fid, 1, 'float32'));
    NrecordDataBlock = double(fread(fid, 1, 'uint16'));
    NanalogFramesPerVideoFrame = double(fread(fid, 1, 'uint16'));
    VideoFrameRate = double(fread(fid, 1, 'float32'));
    AnalogFrameRate = VideoFrameRate * NanalogFramesPerVideoFrame;

    NvideoFrames = EndFrame - StartFrame + 1;
    if NanalogFramesPerVideoFrame > 0
        NanalogChannels = NanalogSamplesPerVideoFrame / NanalogFramesPerVideoFrame;
        if mod(NanalogSamplesPerVideoFrame, NanalogFramesPerVideoFrame) ~= 0
            error('c3d_read_ultra_optimized_fixed:InvalidAnalogHeader', ...
                'Analog samples per frame (%d) not divisible by analog frames per video frame (%d).', ...
                NanalogSamplesPerVideoFrame, NanalogFramesPerVideoFrame);
        end
    else
        NanalogChannels = 0;
    end

    if verbose
        fprintf('C3D Header: Nmarkers=%d, NvideoFrames=%d, NanalogChannels=%d, AnalogPerFrame=%d, Scale=%.6g, StartBlock=%d\n', ...
            Nmarkers, NvideoFrames, NanalogChannels, NanalogFramesPerVideoFrame, Scale, NrecordDataBlock);
    end

    if Nmarkers == 0 && NanalogChannels == 0
        error('c3d_read_ultra_optimized_fixed:EmptyFile', 'File contains neither markers nor analog channels.');
    end
    if NvideoFrames <= 0
        error('c3d_read_ultra_optimized_fixed:InvalidFrames', 'Invalid frame range: %d..%d', StartFrame, EndFrame);
    end

    % 4. Preallocate output arrays
    if Nmarkers > 0
        data.markers = zeros(NvideoFrames, Nmarkers, 3, 'single');
        data.cameraInfo = zeros(NvideoFrames, Nmarkers, 'uint8');
        data.residualError = zeros(NvideoFrames, Nmarkers, 'single');
    else
        data.markers = [];
        data.cameraInfo = [];
        data.residualError = [];
    end

    if NanalogChannels > 0
        data.analog = zeros(NvideoFrames * NanalogFramesPerVideoFrame, NanalogChannels, 'single');
    else
        data.analog = [];
    end

    % 5. Read interleaved frame records from data section
    fseek(fid, (NrecordDataBlock - 1) * 512, 'bof');

    for i = 1:NvideoFrames
        if Nmarkers > 0
            if Scale < 0
                markerBlock = fread(fid, [4, Nmarkers], 'float32');
                if size(markerBlock, 2) ~= Nmarkers
                    error('c3d_read_ultra_optimized_fixed:ReadError', 'Unexpected EOF reading float markers at frame %d.', i);
                end

                coords = single(markerBlock(1:3, :)');
                residCamera = markerBlock(4, :);
                invalidMask = residCamera(:) < 0;
                coords(invalidMask, :) = NaN;
                data.markers(i, :, :) = reshape(coords, [1, Nmarkers, 3]);

                camMask = uint8(max(0, fix(residCamera / 256)));
                resid = single((residCamera - double(camMask) * 256) * abs(Scale));
                resid(invalidMask) = NaN;
                data.cameraInfo(i, :) = camMask;
                data.residualError(i, :) = resid;
            else
                rawBlock = fread(fid, [4, Nmarkers], 'int16');
                if size(rawBlock, 2) ~= Nmarkers
                    error('c3d_read_ultra_optimized_fixed:ReadError', 'Unexpected EOF reading int16 markers at frame %d.', i);
                end

                coords = single(rawBlock(1:3, :)') * single(Scale);
                w4 = typecast(int16(rawBlock(4, :)), 'uint16');
                camMask = uint8(bitshift(w4, -8));
                resByte = typecast(uint8(bitand(w4, uint16(255))), 'int8');
                resid = single(resByte(:)') * single(abs(Scale));

                invalidMask = (resByte(:) < 0) | all(rawBlock(1:3, :) == 0, 1)';
                coords(invalidMask, :) = NaN;
                resid(resByte(:)' < 0) = NaN;

                data.markers(i, :, :) = reshape(coords, [1, Nmarkers, 3]);
                data.cameraInfo(i, :) = camMask;
                data.residualError(i, :) = resid;
            end
        end

        if NanalogChannels > 0
            if Scale < 0
                analogBlock = fread(fid, [NanalogChannels, NanalogFramesPerVideoFrame], 'float32');
            else
                analogBlock = fread(fid, [NanalogChannels, NanalogFramesPerVideoFrame], 'int16');
            end
            if size(analogBlock, 2) ~= NanalogFramesPerVideoFrame
                error('c3d_read_ultra_optimized_fixed:ReadError', 'Unexpected EOF reading analog data at frame %d.', i);
            end
            idxStart = (i - 1) * NanalogFramesPerVideoFrame + 1;
            idxEnd = i * NanalogFramesPerVideoFrame;
            data.analog(idxStart:idxEnd, :) = single(analogBlock');
        end
    end

    % 6. Populate metadata
    data.frameRate = VideoFrameRate;
    data.analogFrameRate = AnalogFrameRate;
    data.startFrame = StartFrame;
    data.endFrame = EndFrame;
    data.nMarkers = Nmarkers;
    data.nAnalogChannels = NanalogChannels;
    data.filename = filename;
    data.scale = Scale;

    if verbose
        fprintf('Loaded C3D: %d markers, %d analog channels, %d video frames.\n', ...
            Nmarkers, NanalogChannels, NvideoFrames);
    end
end

function closeIfOpen(fid)
    if fid ~= -1 && ~isempty(fopen(fid))
        fclose(fid);
    end
end
