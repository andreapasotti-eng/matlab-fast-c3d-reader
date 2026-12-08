function data = c3d_read_safe_fast(filename, verbose)
%C3D_READ_SAFE_FAST Chunk-buffered C3D binary reader with header & size validation.
%   DATA = C3D_READ_SAFE_FAST(FILENAME) validates header offsets and file size
%   and reads marker/analog blocks in memory-bounded chunks (1000 frames/chunk).
%   Supports both float (Scale < 0) and int16 (Scale >= 0) encodings, Intel/VAX/MIPS
%   processor endianness, markers-only, and analog-only C3D files.
%
%   DATA = C3D_READ_SAFE_FAST(FILENAME, VERBOSE) prints diagnostic warnings/info
%   when VERBOSE is true (default: false).

    if nargin < 2 || isempty(verbose)
        verbose = false;
    end

    fid = fopen(filename, 'r', 'l');
    if fid == -1
        error('c3d_read_safe_fast:FileOpenError', 'Cannot open file: %s', filename);
    end

    % 1. Preamble & processor endianness detection
    try
        fseek(fid, 0, 'bof');
        NrecordFirstParameterblock = fread(fid, 1, 'uint8');
        key = fread(fid, 1, 'uint8');
        if isempty(key) || key ~= 80
            error('c3d_read_safe_fast:InvalidFormat', 'Invalid C3D file format.');
        end

        fseek(fid, 512 * (NrecordFirstParameterblock - 1) + 3, 'bof');
        proctype = fread(fid, 1, 'uint8') - 83;
        if proctype == 2
            fclose(fid);
            fid = fopen(filename, 'r', 'd'); % DEC VAX format
        elseif proctype == 3
            fclose(fid);
            fid = fopen(filename, 'r', 'b'); % Big-endian IEEE format
        end
    catch err
        closeIfOpen(fid);
        rethrow(err);
    end
    cleanupObj = onCleanup(@() closeIfOpen(fid)); %#ok<NASGU>

    % 2. Header parsing and validation
    fseek(fid, 2, 'bof');
    nMarkers = double(fread(fid, 1, 'uint16'));
    nAnalogSamples = double(fread(fid, 1, 'uint16'));
    startFrame = double(fread(fid, 1, 'uint16'));
    endFrame = double(fread(fid, 1, 'uint16'));
    fseek(fid, 2, 'cof'); % skip MaxInterpolationGap
    scale = double(fread(fid, 1, 'float32'));
    dataStart = double(fread(fid, 1, 'uint16'));
    analogPerFrame = double(fread(fid, 1, 'uint16'));
    frameRate = double(fread(fid, 1, 'float32'));

    if endFrame < startFrame
        error('c3d_read_safe_fast:InvalidFrames', 'Invalid frame range: %d..%d', startFrame, endFrame);
    end
    nFrames = endFrame - startFrame + 1;

    if analogPerFrame > 0
        if mod(nAnalogSamples, analogPerFrame) ~= 0
            error('c3d_read_safe_fast:InconsistentAnalog', ...
                'Analog samples (%d) not divisible by analogPerFrame (%d).', nAnalogSamples, analogPerFrame);
        end
        nAnalogChannels = nAnalogSamples / analogPerFrame;
    else
        nAnalogChannels = 0;
    end

    if nMarkers == 0 && nAnalogChannels == 0
        error('c3d_read_safe_fast:EmptyFile', 'File contains neither markers nor analog channels.');
    end

    % 3. File size consistency check
    fseek(fid, 0, 'eof');
    fileSize = ftell(fid);
    bytesPerWord = 4 * (scale < 0) + 2 * (scale >= 0);
    wordsPerFrame = nMarkers * 4 + nAnalogChannels * analogPerFrame;
    expectedSize = (dataStart - 1) * 512 + nFrames * wordsPerFrame * bytesPerWord;
    if fileSize < expectedSize
        warning('c3d_read_safe_fast:TruncatedFile', ...
            'File size (%d bytes) is smaller than expected (%d bytes).', fileSize, expectedSize);
    end

    % 4. Preallocate arrays & chunked bulk read
    fseek(fid, (dataStart - 1) * 512, 'bof');

    if nMarkers > 0
        data.markers = zeros(nFrames, nMarkers, 3, 'single');
        data.cameraInfo = zeros(nFrames, nMarkers, 'uint8');
        data.residualError = zeros(nFrames, nMarkers, 'single');
    else
        data.markers = [];
        data.cameraInfo = [];
        data.residualError = [];
    end

    if nAnalogChannels > 0
        data.analog = zeros(nFrames * analogPerFrame, nAnalogChannels, 'single');
    else
        data.analog = [];
    end

    chunkSize = min(1000, nFrames);
    recordSize = 4 * nMarkers + nAnalogChannels * analogPerFrame;

    for chunkStart = 1:chunkSize:nFrames
        chunkEnd = min(chunkStart + chunkSize - 1, nFrames);
        currentChunk = chunkEnd - chunkStart + 1;

        if scale < 0
            chunkData = fread(fid, [recordSize, currentChunk], 'float32');
            if size(chunkData, 2) ~= currentChunk
                error('c3d_read_safe_fast:ReadError', 'Unexpected EOF reading float chunk at frame %d.', chunkStart);
            end

            for i = 1:currentChunk
                frameIdx = chunkStart + i - 1;
                if nMarkers > 0
                    frameData = reshape(chunkData(1:4 * nMarkers, i), [4, nMarkers]);
                    coords = single(frameData(1:3, :)');
                    residCamera = frameData(4, :);
                    invalidMask = residCamera(:) < 0;
                    coords(invalidMask, :) = NaN;

                    camMask = uint8(max(0, fix(residCamera / 256)));
                    resid = single((residCamera - double(camMask) * 256) * abs(scale));
                    resid(invalidMask) = NaN;

                    data.markers(frameIdx, :, :) = reshape(coords, [1, nMarkers, 3]);
                    data.cameraInfo(frameIdx, :) = camMask;
                    data.residualError(frameIdx, :) = resid;
                end

                if nAnalogChannels > 0
                    analogStart = (frameIdx - 1) * analogPerFrame + 1;
                    analogEnd = frameIdx * analogPerFrame;
                    analogData = chunkData(4 * nMarkers + 1:end, i);
                    data.analog(analogStart:analogEnd, :) = single(reshape(analogData, [nAnalogChannels, analogPerFrame])');
                end
            end
        else
            chunkData = fread(fid, [recordSize, currentChunk], 'int16');
            if size(chunkData, 2) ~= currentChunk
                error('c3d_read_safe_fast:ReadError', 'Unexpected EOF reading int16 chunk at frame %d.', chunkStart);
            end

            for i = 1:currentChunk
                frameIdx = chunkStart + i - 1;
                if nMarkers > 0
                    frameData = reshape(chunkData(1:4 * nMarkers, i), [4, nMarkers]);
                    coords = single(frameData(1:3, :)') * single(scale);

                    w4 = typecast(int16(frameData(4, :)), 'uint16');
                    camMask = uint8(bitshift(w4, -8));
                    resByte = typecast(uint8(bitand(w4, uint16(255))), 'int8');
                    resid = single(resByte(:)') * single(abs(scale));

                    invalidMask = (resByte(:) < 0) | all(frameData(1:3, :) == 0, 1)';
                    coords(invalidMask, :) = NaN;
                    resid(resByte(:)' < 0) = NaN;

                    data.markers(frameIdx, :, :) = reshape(coords, [1, nMarkers, 3]);
                    data.cameraInfo(frameIdx, :) = camMask;
                    data.residualError(frameIdx, :) = resid;
                end

                if nAnalogChannels > 0
                    analogStart = (frameIdx - 1) * analogPerFrame + 1;
                    analogEnd = frameIdx * analogPerFrame;
                    analogData = chunkData(4 * nMarkers + 1:end, i);
                    data.analog(analogStart:analogEnd, :) = single(reshape(analogData, [nAnalogChannels, analogPerFrame])');
                end
            end
        end
    end

    % 5. Metadata
    data.frameRate = frameRate;
    data.analogFrameRate = frameRate * analogPerFrame;
    data.startFrame = startFrame;
    data.endFrame = endFrame;
    data.nMarkers = nMarkers;
    data.nAnalogChannels = nAnalogChannels;
    data.filename = filename;
    data.scale = scale;

    if verbose
        fprintf('Loaded C3D (chunked): %d markers, %d analog channels, %d frames.\n', ...
            nMarkers, nAnalogChannels, nFrames);
    end
end

function closeIfOpen(fid)
    if fid ~= -1 && ~isempty(fopen(fid))
        fclose(fid);
    end
end
